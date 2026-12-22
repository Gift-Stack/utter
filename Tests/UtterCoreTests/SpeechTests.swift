import Foundation
import Testing
@testable import UtterCore

@Suite struct QuietSpeechBoostTests {
    static func tone(amplitude: Float, count: Int = 1024) -> [Float] {
        (0..<count).map { amplitude * sin(Float($0) * 2 * .pi * 220 / 16_000) }
    }

    static func rms(_ samples: [Float]) -> Float {
        (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
    }

    @Test func whisperIsRaisedTowardSpeakingLevel() {
        var boost = QuietSpeechBoost()
        var block = Self.tone(amplitude: 0.014)
        for _ in 0..<20 { block = Self.tone(amplitude: 0.014); boost.process(&block) }
        #expect(Self.rms(block) > 0.07)
        #expect(boost.gain <= boost.maxGain)
    }

    @Test func normalSpeechIsLeftAlone() {
        var boost = QuietSpeechBoost()
        var block = Self.tone(amplitude: 0.3)
        for _ in 0..<10 { block = Self.tone(amplitude: 0.3); boost.process(&block) }
        #expect(abs(Self.rms(block) - Self.rms(Self.tone(amplitude: 0.3))) < 0.001)
        #expect(boost.gain == 1)
    }

    @Test func pausesDoNotChaseRoomNoise() {
        var boost = QuietSpeechBoost()
        var silence = Self.tone(amplitude: 0.001)
        for _ in 0..<50 { boost.process(&silence) }
        #expect(boost.gain == 1)
    }

    @Test func boostedPeaksNeverClip() {
        var boost = QuietSpeechBoost()
        for _ in 0..<20 { var quiet = Self.tone(amplitude: 0.014); boost.process(&quiet) }
        var shout = Self.tone(amplitude: 0.9)
        boost.process(&shout)
        #expect(shout.allSatisfy { abs($0) <= 1 })
    }
}

@Suite struct LanguagePickTests {
    @Test func picksTheLanguageItHeardMostConfidently() {
        let picked = LanguagePick.best([
            TranscriptCandidate(localeIdentifier: "en_US", text: "Ella dice que el tren sale a las ocho.", confidence: 0.41),
            TranscriptCandidate(localeIdentifier: "es_ES", text: "Ella dice que el tren sale a las ocho.", confidence: 0.93),
        ])
        #expect(picked?.localeIdentifier == "es_ES")
    }

    @Test func textInTheWrongLanguageCountsAgainstIt() {
        let picked = LanguagePick.best([
            TranscriptCandidate(localeIdentifier: "en_US", text: "Can you send the deck to Tunde before Thursday?", confidence: 0.8),
            TranscriptCandidate(localeIdentifier: "fr_FR", text: "Can you send the deck to Tunde before Thursday?", confidence: 0.82),
        ])
        #expect(picked?.localeIdentifier == "en_US")
    }

    @Test func mainLanguageWinsCloseCalls() {
        let picked = LanguagePick.best([
            TranscriptCandidate(localeIdentifier: "en_US", text: "ok", confidence: 0.7),
            TranscriptCandidate(localeIdentifier: "de_DE", text: "ok", confidence: 0.72),
        ])
        #expect(picked?.localeIdentifier == "en_US")
    }

    @Test func emptyTranscriptsNeverWin() {
        let picked = LanguagePick.best([
            TranscriptCandidate(localeIdentifier: "en_US", text: " ", confidence: 0.99),
            TranscriptCandidate(localeIdentifier: "pt_BR", text: "Bom dia, tudo bem?", confidence: 0.6),
        ])
        #expect(picked?.localeIdentifier == "pt_BR")
    }

    @Test func otherLanguagesComeAfterTheMainOne() {
        var settings = Settings()
        settings.localeIdentifier = "en_GB"
        settings.otherLanguages = ["fr_FR", "en_GB", "es_ES"]
        #expect(settings.dictationLanguages == ["en_GB", "fr_FR", "es_ES"])
    }
}
