import AppKit
import ApplicationServices
import UtterCore

/// After a dictation lands, watches the field for a short while. When the user retypes a
/// word Utter got wrong (usually a name), that word is added to the dictionary.
@MainActor
final class EditWatcher {
    var onLearned: ([String]) -> Void = { _ in }

    private var timer: Timer?
    private var element: AXUIElement?
    private var inserted = ""
    private var baseline = ""
    private var insertedRange = NSRange()
    private var startedAt = Date()
    private var lastSeen = ""

    func watch(element: AXUIElement?, inserted text: String) {
        stop()
        guard let element else { return }
        self.element = element
        inserted = text.trimmed
        startedAt = Date()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard let self, self.element === element, let value: String = ContextCapture.attribute(element, kAXValueAttribute) else { return }
            let range = (value as NSString).range(of: self.inserted, options: .backwards)
            guard range.location != NSNotFound else { return }
            self.baseline = value
            self.lastSeen = value
            self.insertedRange = range
            self.timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.poll() }
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        element = nil
    }

    private func poll() {
        guard let element, Date().timeIntervalSince(startedAt) < 60 else { finish(); return }
        guard let value: String = ContextCapture.attribute(element, kAXValueAttribute) else { finish(); return }
        if value == lastSeen, value != baseline {
            finish()
            return
        }
        lastSeen = value
    }

    /// Runs once the field stops changing, so a word half-way through being typed is not learned.
    private func finish() {
        defer { stop() }
        guard lastSeen != baseline, let edited = editedInsertion(in: lastSeen) else { return }
        let words = EditLearning.learnedWords(inserted: inserted, edited: edited) { word in
            NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0).location == NSNotFound
        }
        if !words.isEmpty { onLearned(words) }
    }

    private func editedInsertion(in current: String) -> String? {
        let base = baseline as NSString, now = current as NSString
        let prefix = base.substring(to: insertedRange.location)
        let suffix = base.substring(from: insertedRange.location + insertedRange.length)
        guard current.hasPrefix(prefix), current.hasSuffix(suffix), now.length >= prefix.utf16.count + suffix.utf16.count else { return nil }
        return now.substring(with: NSRange(location: (prefix as NSString).length, length: now.length - (prefix as NSString).length - (suffix as NSString).length))
    }
}
