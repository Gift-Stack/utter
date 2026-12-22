import Foundation

public struct UsageStats: Sendable {
    public var totalWords: Int
    public var wordsThisWeek: Int
    public var averageWPM: Int
    public var currentStreak: Int
    public var longestStreak: Int
    public var dictations: Int
    public var minutesSaved: Int
    public var wordsByDay: [Date: Int]
    public var categoryShare: [AppCategory: Double]

    /// Typing speed used to estimate time saved, in words per minute.
    static let typingWPM = 40.0

    public static func compute(_ history: [HistoryEntry], now: Date = Date(), calendar: Calendar = .current) -> UsageStats {
        let total = history.reduce(0) { $0 + $1.wordCount }
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: now) ?? now
        let week = history.filter { $0.date >= weekAgo }.reduce(0) { $0 + $1.wordCount }

        let timed = history.filter { $0.durationSeconds >= 1.5 && $0.mode == .dictation }
        let words = timed.reduce(0) { $0 + $1.wordCount }
        let seconds = timed.reduce(0.0) { $0 + $1.durationSeconds }
        let wpm = seconds > 0 ? Int((Double(words) / (seconds / 60)).rounded()) : 0

        var byDay: [Date: Int] = [:]
        for entry in history { byDay[calendar.startOfDay(for: entry.date), default: 0] += entry.wordCount }

        let days = Set(byDay.keys)
        var current = 0
        var cursor = calendar.startOfDay(for: now)
        if !days.contains(cursor) { cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor }
        while days.contains(cursor) {
            current += 1
            cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor
        }
        var longest = 0, run = 0
        var previous: Date?
        for day in days.sorted() {
            if let p = previous, calendar.date(byAdding: .day, value: 1, to: p) == day { run += 1 } else { run = 1 }
            longest = max(longest, run)
            previous = day
        }

        var share: [AppCategory: Double] = [:]
        if total > 0 {
            for entry in history { share[entry.category, default: 0] += Double(entry.wordCount) / Double(total) }
        }
        let typingMinutes = Double(total) / typingWPM
        let speakingMinutes = history.reduce(0.0) { $0 + $1.durationSeconds } / 60
        return UsageStats(
            totalWords: total, wordsThisWeek: week, averageWPM: wpm, currentStreak: current, longestStreak: longest,
            dictations: history.count, minutesSaved: max(0, Int((typingMinutes - speakingMinutes).rounded())), wordsByDay: byDay,
            categoryShare: share)
    }

    /// A playful yardstick for the total ("2 books"), using 80k words per book.
    public var milestone: String? {
        switch totalWords {
        case 80_000...: "You've written \(totalWords / 80_000) book\(totalWords >= 160_000 ? "s" : "")' worth"
        case 20_000...: "That's \(totalWords / 4_000) blog posts' worth"
        case 1_000...: "That's \(totalWords / 250) pages' worth"
        default: nil
        }
    }
}

public enum EditLearning {
    /// Words the user typed over Utter's output that look like names or jargon it got wrong.
    /// `isKnownWord` should return true for ordinary dictionary words, which are not worth learning.
    public static func learnedWords(inserted: String, edited: String, isKnownWord: (String) -> Bool) -> [String] {
        let a = tokens(inserted), b = tokens(edited)
        guard !a.isEmpty, !b.isEmpty, abs(a.count - b.count) <= max(3, a.count / 3) else { return [] }
        let pairs = substitutions(a, b)
        var out: [String] = []
        for (old, new) in pairs {
            guard new.count >= 2, new.count <= 40, old.lowercased() != new.lowercased() else { continue }
            guard new.rangeOfCharacter(from: .letters) != nil else { continue }
            let similar = similarity(old.lowercased(), new.lowercased()) >= 0.45 || soundsAlike(old, new)
            guard similar else { continue }
            if isKnownWord(new.lowercased()) && new.first?.isUppercase != true { continue }
            if !out.contains(new) { out.append(new) }
        }
        return out
    }

    static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map { $0.trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }
    }

    /// Aligns two token lists and returns the one-for-one substitutions between them.
    static func substitutions(_ a: [String], _ b: [String]) -> [(String, String)] {
        let n = a.count, m = b.count
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { dp[i][0] = i }
        for j in 0...m { dp[0][j] = j }
        if n > 0 && m > 0 {
            for i in 1...n {
                for j in 1...m {
                    let cost = a[i - 1].lowercased() == b[j - 1].lowercased() ? 0 : 1
                    dp[i][j] = min(dp[i - 1][j] + 1, dp[i][j - 1] + 1, dp[i - 1][j - 1] + cost)
                }
            }
        }
        var i = n, j = m
        var out: [(String, String)] = []
        while i > 0 && j > 0 {
            let cost = a[i - 1].lowercased() == b[j - 1].lowercased() ? 0 : 1
            if dp[i][j] == dp[i - 1][j - 1] + cost {
                if cost == 1 { out.append((a[i - 1], b[j - 1])) }
                i -= 1; j -= 1
            } else if dp[i][j] == dp[i - 1][j] + 1 {
                i -= 1
            } else {
                j -= 1
            }
        }
        return out.reversed()
    }

    public static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(a), y = Array(b)
        if x.isEmpty || y.isEmpty { return 0 }
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i] + Array(repeating: 0, count: y.count)
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
    }

    /// Rough phonetic key: first letter plus consonant classes, Soundex style.
    static func soundsAlike(_ a: String, _ b: String) -> Bool {
        func key(_ s: String) -> String {
            let codes: [Character: Character] = [
                "b": "1", "f": "1", "p": "1", "v": "1", "c": "2", "g": "2", "j": "2", "k": "2", "q": "2", "s": "2", "x": "2", "z": "2",
                "d": "3", "t": "3", "l": "4", "m": "5", "n": "5", "r": "6",
            ]
            let letters = s.lowercased().filter(\.isLetter)
            guard let first = letters.first else { return "" }
            var out = String(first)
            var last = codes[first]
            for ch in letters.dropFirst() {
                let code = codes[ch]
                if let code, code != last { out.append(code) }
                last = code
            }
            return String(out.prefix(4))
        }
        let ka = key(a), kb = key(b)
        return !ka.isEmpty && ka.dropFirst() == kb.dropFirst() && ka.count >= 2
    }
}
