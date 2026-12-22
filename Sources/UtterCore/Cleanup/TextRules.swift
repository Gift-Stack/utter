import Foundation

/// Deterministic text handling that runs with or without an AI provider.
public enum TextRules {
    // MARK: Dictionary replacements

    /// Applies "misspelling → correct" rules, whole words, case-insensitive, longest first.
    public static func applyReplacements(_ text: String, entries: [DictionaryEntry]) -> (String, Int) {
        var out = text
        var count = 0
        let rules = entries.compactMap { e -> (String, String)? in
            guard let r = e.replacement, !e.phrase.trimmed.isEmpty else { return nil }
            return (e.phrase.trimmed, r)
        }.sorted { $0.0.count > $1.0.count }
        for (phrase, replacement) in rules {
            let pattern = "(?<![\\p{L}\\p{N}])" + flexiblePattern(phrase) + "(?![\\p{L}\\p{N}])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(out.startIndex..., in: out)
            let hits = regex.numberOfMatches(in: out, range: range)
            if hits > 0 {
                count += hits
                out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
            }
        }
        return (out, count)
    }

    /// Matches a phrase while tolerating the punctuation and spacing a recognizer adds.
    static func flexiblePattern(_ phrase: String) -> String {
        phrase.split(whereSeparator: { $0.isWhitespace || $0 == "-" }).map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: "[\\s,.;:!?-]+")
    }

    // MARK: Snippets

    public struct SnippetMatch: Sendable {
        public var text: String
        public var tokens: [String: String]
    }

    /// Swaps spoken snippet triggers for opaque tokens so the AI pass cannot reword them.
    public static func tokenizeSnippets(_ text: String, snippets: [Snippet]) -> SnippetMatch {
        var out = text
        var tokens: [String: String] = [:]
        var n = 0
        for snippet in snippets.sorted(by: { $0.trigger.count > $1.trigger.count }) where !snippet.trigger.trimmed.isEmpty {
            let pattern = "(?<![\\p{L}\\p{N}])" + flexiblePattern(snippet.trigger.trimmed) + "(?![\\p{L}\\p{N}])[.!?,]?"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            while let match = regex.firstMatch(in: out, range: NSRange(out.startIndex..., in: out)), let r = Range(match.range, in: out) {
                n += 1
                let token = "⟦S\(n)⟧"
                tokens[token] = snippet.expansion
                out.replaceSubrange(r, with: token)
            }
        }
        return SnippetMatch(text: out, tokens: tokens)
    }

    public static func expandSnippets(_ text: String, tokens: [String: String]) -> String {
        var out = text
        for (token, expansion) in tokens { out = out.replacingOccurrences(of: token, with: expansion) }
        return out
    }

    public static func hasAllTokens(_ text: String, tokens: [String: String]) -> Bool {
        tokens.keys.allSatisfy { text.contains($0) }
    }

    // MARK: Press enter

    /// Strips a trailing spoken "press enter" and reports whether it was there.
    public static func stripPressEnter(_ text: String) -> (String, Bool) {
        let pattern = "[\\s,.;:!?-]*\\b(press|hit)[\\s,.]+(enter|return)\\b[\\s.!?]*$"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return (text, false) }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range), let r = Range(match.range, in: text) else { return (text, false) }
        var out = text
        out.removeSubrange(r)
        return (out.trimmed, true)
    }

    // MARK: Rules-only cleanup

    static let fillerPattern = try! NSRegularExpression(
        pattern: "(?<![\\p{L}])(?:u+h+m*|u+m+|e+r+m+|e+r+|a+h+|h+m+|m+m+)(?![\\p{L}])[,.]?\\s*", options: [.caseInsensitive])

    /// Fallback cleanup used when no AI provider answers in time.
    public static func basicCleanup(_ text: String, level: CleanupLevel) -> String {
        var out = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmed
        out = applySpokenCommands(out)
        guard level != .none else { return capitalizeSentences(out) }
        out = fillerPattern.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "")
        out = out.replacingOccurrences(of: "(?i)\\b(?!(?:had|that|is)\\b)(\\w+)(\\s+\\1\\b)+", with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: " +([,.!?;:])", with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: "^[,.;:\\s]+", with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
        return capitalizeSentences(out.trimmed)
    }

    static func applySpokenCommands(_ text: String) -> String {
        var out = text
        let rules: [(String, String)] = [
            ("[,.]?\\s*\\bnew paragraph\\b[,.]?\\s*", "\n\n"),
            ("[,.]?\\s*\\b(new line|next line|line break)\\b[,.]?\\s*", "\n"),
        ]
        for (pattern, replacement) in rules {
            out = out.replacingOccurrences(of: "(?i)" + pattern, with: replacement, options: .regularExpression)
        }
        // "scratch that" removes the sentence or clause spoken right before it.
        while let range = out.range(of: "(?i)[^.!?\\n]*[,.]?\\s*\\bscratch that\\b[,.!]?\\s*", options: .regularExpression) {
            out.replaceSubrange(range, with: " ")
        }
        return out.replacingOccurrences(of: "(?m)^ +| +$", with: "", options: .regularExpression)
            .replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
    }

    static func capitalizeSentences(_ text: String) -> String {
        var out = ""
        var capitalizeNext = true
        for ch in text {
            if capitalizeNext, ch.isLetter {
                out.append(contentsOf: ch.uppercased())
                capitalizeNext = false
            } else {
                out.append(ch)
                if ".!?\n".contains(ch) { capitalizeNext = true }
            }
        }
        return out.replacingOccurrences(of: "(?<![\\p{L}])i(?=['’ ]|$)", with: "I", options: .regularExpression)
    }

    public static func applyTone(_ text: String, tone: Tone) -> String {
        switch tone {
        case .formal, .excited:
            return text
        case .casual:
            return dropFinalPeriod(text)
        case .veryCasual:
            return dropFinalPeriod(text).lowercased()
        }
    }

    static func dropFinalPeriod(_ text: String) -> String {
        guard text.hasSuffix("."), !text.hasSuffix("..") else { return text }
        let lastLine = text.split(separator: "\n").last.map(String.init) ?? text
        // A one-line message reads like chat; keep periods inside multi-sentence prose blocks.
        if lastLine.hasPrefix("- ") || lastLine.range(of: "^\\d+\\.", options: .regularExpression) != nil { return text }
        return String(text.dropLast())
    }

    // MARK: AI output hygiene

    /// Removes wrappers models sometimes add around the answer.
    public static func sanitize(_ output: String, transcript: String) -> String {
        var out = output.trimmed
        out = out.replacingOccurrences(of: "^```[a-zA-Z]*\\n?|\\n?```$", with: "", options: .regularExpression)
        for tag in ["transcript", "text", "output", "cleaned", "insert"] {
            out = out.replacingOccurrences(of: "(?i)^<\(tag)>\\s*|\\s*</\(tag)>$", with: "", options: .regularExpression)
        }
        let preamble = "(?i)^(here('s| is) (the )?(cleaned|edited|corrected|final)[^:\\n]*:|cleaned( up)? (text|transcript):|sure[,!]? here[^:\\n]*:)\\s*"
        out = out.replacingOccurrences(of: preamble, with: "", options: .regularExpression)
        let quoted = (out.hasPrefix("\"") && out.hasSuffix("\"")) || (out.hasPrefix("“") && out.hasSuffix("”"))
        if quoted, out.count > 2, !transcript.trimmed.hasPrefix("\""), !transcript.trimmed.hasPrefix("“") {
            out = String(out.dropFirst().dropLast())
        }
        return out.trimmed
    }

    /// True when a "cleanup" looks like the model answered or embellished instead of editing.
    public static func looksLikeDrift(_ output: String, transcript: String, level: CleanupLevel) -> Bool {
        let inWords = max(transcript.wordCount, 1), outWords = output.wordCount
        if outWords == 0 { return true }
        let ceiling = Double(inWords) * (level == .medium ? 1.6 : 1.9) + 12
        return Double(outWords) > ceiling
    }

    // MARK: Fitting into the cursor position

    /// Adds the space or casing the surrounding text needs, the way a person typing would.
    public static func fit(_ text: String, before: String?, after: String?) -> String {
        var out = text
        if let before, let last = before.last {
            let lastMeaningful = before.last { $0 != " " && $0 != "\t" }
            let midSentence = lastMeaningful.map { !".!?\n:".contains($0) } ?? false
            if !last.isWhitespace, !"([{\"'“‘/@#\n".contains(last), let first = out.first, !",.;:!?)]}".contains(first) {
                out = " " + out
            }
            if midSentence, let firstLetterIndex = out.firstIndex(where: { $0.isLetter }) {
                let word = out[firstLetterIndex...].prefix { $0.isLetter }
                let isAcronymOrI = word == "I" || (word.count > 1 && word == word.uppercased())
                if !isAcronymOrI, word.first?.isUppercase == true, commonWords.contains(word.lowercased()) {
                    out.replaceSubrange(firstLetterIndex...firstLetterIndex, with: String(out[firstLetterIndex]).lowercased())
                }
            }
        }
        if let after, let next = after.first, next.isLetter || next.isNumber {
            if out.hasSuffix(".") && !out.hasSuffix("..") { out.removeLast() }
            if !out.hasSuffix(" ") { out += " " }
        }
        return out
    }

    public static let commonWords: Set<String> = [
        "the", "a", "an", "and", "but", "or", "so", "because", "then", "that", "this", "these", "those", "it", "its", "we",
        "you", "they", "he", "she", "my", "your", "our", "their", "to", "of", "in", "on", "for", "with", "at", "by", "from",
        "about", "as", "if", "when", "while", "which", "who", "what", "where", "how", "why", "is", "are", "was", "were", "be",
        "will", "would", "can", "could", "should", "also", "just", "maybe", "not", "no", "yes", "all", "some", "any", "more",
        "there", "here", "let's", "lets", "please", "thanks", "thank", "actually", "really", "very", "even", "still", "too",
    ]
}
