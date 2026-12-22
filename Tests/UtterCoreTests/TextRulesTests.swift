import Foundation
import Testing
@testable import UtterCore

@Suite struct TextRulesTests {
    @Test func dictionaryReplacesWholeWordsOnly() {
        let entries = [DictionaryEntry(phrase: "toon day", replacement: "Tunde"), DictionaryEntry(phrase: "Vantly")]
        let (out, count) = TextRules.applyReplacements("send it to Toon Day and toon daylight", entries: entries)
        #expect(out == "send it to Tunde and toon daylight")
        #expect(count == 1)
    }

    @Test func snippetsSurviveTheAIPassAsTokens() {
        let snippets = [Snippet(trigger: "my calendar link", expansion: "https://cal.com/me"), Snippet(trigger: "calendar", expansion: "WRONG")]
        let match = TextRules.tokenizeSnippets("Here is My Calendar Link.", snippets: snippets)
        #expect(match.tokens.count == 1)
        #expect(!match.text.lowercased().contains("calendar"))
        #expect(TextRules.hasAllTokens(match.text, tokens: match.tokens))
        #expect(TextRules.expandSnippets(match.text, tokens: match.tokens) == "Here is https://cal.com/me")
    }

    @Test func pressEnterIsStrippedAndReported() {
        let (out, pressed) = TextRules.stripPressEnter("ship it, press enter.")
        #expect(out == "ship it")
        #expect(pressed)
        #expect(TextRules.stripPressEnter("press enter to continue the install").1 == false)
    }

    @Test func basicCleanupDropsFillersAndRepeats() {
        let out = TextRules.basicCleanup("um so i i think we should uh ship it", level: .light)
        #expect(out == "So I think we should ship it")
    }

    @Test func basicCleanupHonoursSpokenCommands() {
        let out = TextRules.basicCleanup("first point new line second point. this is wrong scratch that done", level: .light)
        #expect(out == "First point\nSecond point. Done")
    }

    @Test func noneLevelKeepsFillers() {
        #expect(TextRules.basicCleanup("um hello", level: .none) == "Um hello")
    }

    @Test func casualToneDropsTheFinalPeriod() {
        #expect(TextRules.applyTone("Sounds good.", tone: .casual) == "Sounds good")
        #expect(TextRules.applyTone("Sounds good.", tone: .veryCasual) == "sounds good")
        #expect(TextRules.applyTone("Sounds good.", tone: .formal) == "Sounds good.")
    }

    @Test func sanitizeStripsModelWrappers() {
        #expect(TextRules.sanitize("Here's the cleaned text: Hello there.", transcript: "hello there") == "Hello there.")
        #expect(TextRules.sanitize("```\nHello\n```", transcript: "hello") == "Hello")
        #expect(TextRules.sanitize("\"Hello\"", transcript: "hello") == "Hello")
        #expect(TextRules.sanitize("<transcript>Hi</transcript>", transcript: "hi") == "Hi")
    }

    @Test func driftCatchesAnswersInsteadOfEdits() {
        let transcript = "what is the capital of france"
        let answer = String(repeating: "The capital of France is Paris, a city known for many things. ", count: 4)
        #expect(TextRules.looksLikeDrift(answer, transcript: transcript, level: .light))
        #expect(!TextRules.looksLikeDrift("What is the capital of France?", transcript: transcript, level: .light))
    }

    @Test func fitAddsSpaceAndLowercasesMidSentence() {
        #expect(TextRules.fit("The meeting moved.", before: "Quick update:", after: nil) == " The meeting moved.")
        #expect(TextRules.fit("The meeting moved", before: "I heard that", after: nil) == " the meeting moved")
        #expect(TextRules.fit("Then.", before: "See you ", after: "at noon") == "then ")
        #expect(TextRules.fit("Tunde.", before: "Ask ", after: nil) == "Tunde.")
        #expect(TextRules.fit("I agree.", before: "and", after: nil) == " I agree.")
        #expect(TextRules.fit("Hello.", before: "Hi. ", after: nil) == "Hello.")
    }
}

@Suite struct EditLearningTests {
    @Test func learnsMisheardNames() {
        let words = EditLearning.learnedWords(inserted: "Send the deck to Toonday today", edited: "Send the deck to Tunde today") { _ in false }
        #expect(words == ["Tunde"])
    }

    @Test func ignoresRewritesAndOrdinaryWords() {
        let rewrite = EditLearning.learnedWords(inserted: "Send the deck today", edited: "Please forward the slides tomorrow morning") { _ in true }
        #expect(rewrite.isEmpty)
        let ordinary = EditLearning.learnedWords(inserted: "the cat sat", edited: "the cap sat") { _ in true }
        #expect(ordinary.isEmpty)
    }
}

@Suite struct StatsTests {
    func entry(_ words: String, daysAgo: Int, seconds: Double = 10, now: Date) -> HistoryEntry {
        HistoryEntry(date: now.addingTimeInterval(Double(-daysAgo) * 86_400), rawText: words, finalText: words, appName: "Notes",
                     bundleID: "com.apple.Notes", category: .other, provider: "Codex", durationSeconds: seconds, processingMs: 900)
    }

    @Test func streaksAndTotals() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let history = [0, 1, 2, 5, 6].map { entry("one two three four five", daysAgo: $0, now: now) }
        let stats = UsageStats.compute(history, now: now, calendar: calendar)
        #expect(stats.totalWords == 25)
        #expect(stats.dictations == 5)
        #expect(stats.currentStreak == 3)
        #expect(stats.longestStreak == 3)
        #expect(stats.averageWPM == 30)
    }

    @Test func emptyHistory() {
        let stats = UsageStats.compute([])
        #expect(stats.totalWords == 0)
        #expect(stats.currentStreak == 0)
    }
}

@Suite struct ClassifierTests {
    @Test func categories() {
        #expect(AppClassifier.category(bundleID: "com.tinyspeck.slackmacgap", appName: nil, windowTitle: nil, url: nil) == .work)
        #expect(AppClassifier.category(bundleID: "com.apple.mail", appName: nil, windowTitle: nil, url: nil) == .email)
        #expect(AppClassifier.category(bundleID: "com.apple.MobileSMS", appName: nil, windowTitle: nil, url: nil) == .personal)
        #expect(AppClassifier.category(bundleID: "com.google.Chrome", appName: nil, windowTitle: nil, url: "https://mail.google.com/mail/u/0") == .email)
        #expect(AppClassifier.isCodeEditor(bundleID: "com.todesktop.230313mzl4w4u92"))
        #expect(AppClassifier.isTerminal(bundleID: "com.apple.Terminal"))
    }

    @Test func promptCarriesContext() {
        let input = PromptBuilder.CleanupInput(
            transcript: "hello",
            context: DictationContext(appName: "Slack", bundleID: "com.tinyspeck.slackmacgap", textBeforeCursor: "Hey team,"),
            tone: .casual, level: .light, dictionary: ["Vantly"], fileTagging: false)
        let message = PromptBuilder.cleanupUserMessage(input)
        #expect(message.contains("hello"))
        #expect(message.contains("Vantly"))
        #expect(message.contains("Hey team,"))
    }
}
