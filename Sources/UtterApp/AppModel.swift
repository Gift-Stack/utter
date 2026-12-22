import AppKit
import Observation
import UtterCore

/// Everything the hub and the bar show, kept in step with the files the CLI also writes.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    private(set) var settings: Settings
    private(set) var history: [HistoryEntry] = []
    private(set) var dictionary: [DictionaryEntry] = []
    private(set) var snippets: [Snippet] = []
    private(set) var statuses: [ProviderStatus] = []
    private(set) var signingIn: ProviderID?
    @ObservationIgnored private var signInWatch: Task<Void, Never>?
    private(set) var detecting = false
    /// True while a key picker is listening; the dictation key stays off meanwhile.
    @ObservationIgnored var recordingKey = false { didSet { onRecordingKeyChange?(recordingKey) } }
    @ObservationIgnored var onRecordingKeyChange: ((Bool) -> Void)?
    private(set) var stats = UsageStats.compute([])
    var accessibilityGranted = Permissions.accessibility
    var microphoneGranted = Permissions.microphone == .authorized
    var hotkeyActive = false
    var speechReady: AppleTranscriber.Readiness?
    var speechDownloadProgress: Double?
    var otherSpeechReady: [String: AppleTranscriber.Readiness] = [:]
    var otherSpeechProgress: [String: Double] = [:]

    let store = Store.shared
    private var watcher: StoreWatcher?
    private var reloadPending = false

    private init() {
        settings = store.loadSettings()
        reload()
        watcher = StoreWatcher { [weak self] in
            Task { @MainActor in self?.scheduleReload() }
        }
    }

    var activeProvider: ProviderID? { ProviderRegistry.shared.preferredProvider(for: settings) }

    var lastEntry: HistoryEntry? { history.first }

    func update(_ change: (inout Settings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        settings = next
        store.saveSettings(next)
    }

    func reload() {
        settings = store.loadSettings()
        history = store.loadHistory(limit: 2000)
        dictionary = store.loadDictionary().sorted { $0.addedAt > $1.addedAt }
        snippets = store.loadSnippets().sorted { $0.addedAt > $1.addedAt }
        stats = UsageStats.compute(history)
        statuses = ProviderRegistry.shared.cachedStatuses
    }

    private func scheduleReload() {
        guard !reloadPending else { return }
        reloadPending = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            reloadPending = false
            reload()
        }
    }

    /// Set by snapshots of a finished setup, which run outside the app bundle and so never hold its permissions.
    @ObservationIgnored var permissionsOverride: Bool?

    func refreshPermissions() {
        if let granted = permissionsOverride {
            accessibilityGranted = granted
            microphoneGranted = granted
            return
        }
        accessibilityGranted = Permissions.accessibility
        microphoneGranted = Permissions.microphone == .authorized
    }

    func detectProviders() async {
        guard !detecting else { return }
        detecting = true
        statuses = await ProviderRegistry.shared.detectAll()
        detecting = false
        ProviderRegistry.shared.warmUp(settings: settings)
    }

    /// Opens Terminal on the provider's own sign-in command, then watches for it to finish.
    func signIn(_ id: ProviderID) {
        guard let arguments = id.signInArguments, let executable = statuses.first(where: { $0.id == id })?.executable else { return }
        let quoted = ([executable] + arguments).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        let script = """
        #!/bin/zsh -l
        clear
        echo "Signing in to \(id.displayName) for Utter. Finish in the browser window that opens."
        echo
        \(quoted)
        echo
        echo "All set. You can close this window; Utter picks up the sign-in by itself."
        """
        Paths.ensure()
        let url = Paths.workdir.appendingPathComponent("sign-in-\(id.rawValue).command")
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        } catch { return }
        NSWorkspace.shared.open(url)
        signingIn = id
        signInWatch?.cancel()
        signInWatch = Task { @MainActor in
            for _ in 0..<100 {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                if let status = await ProviderRegistry.shared.detect(id), status.state.isReady {
                    await detectProviders()
                    break
                }
            }
            if signingIn == id { signingIn = nil }
        }
    }

    func checkSpeech() async {
        speechReady = await AppleTranscriber.shared.readiness(engine: settings.engine, localeIdentifier: settings.localeIdentifier)
    }

    func checkOtherLanguages() async {
        for id in settings.otherLanguages {
            otherSpeechReady[id] = await AppleTranscriber.shared.readiness(engine: settings.engine, localeIdentifier: id)
        }
    }

    func addLanguage(_ id: String) {
        guard id != settings.localeIdentifier, !settings.otherLanguages.contains(id) else { return }
        update { $0.otherLanguages.append(id) }
    }

    /// Fetches a new language's speech model straight away, so it works on the next dictation.
    func prepareLanguage(_ id: String) async {
        let readiness = await AppleTranscriber.shared.readiness(engine: settings.engine, localeIdentifier: id)
        otherSpeechReady[id] = readiness
        if readiness == .needsDownload { await installLanguage(id) }
    }

    func removeLanguage(_ id: String) {
        update { $0.otherLanguages.removeAll { $0 == id } }
        otherSpeechReady[id] = nil
        otherSpeechProgress[id] = nil
    }

    func installLanguage(_ id: String) async {
        otherSpeechProgress[id] = 0
        try? await AppleTranscriber.shared.installAssets(engine: settings.engine, localeIdentifier: id) { p in
            Task { @MainActor in AppModel.shared.otherSpeechProgress[id] = p }
        }
        otherSpeechProgress[id] = nil
        otherSpeechReady[id] = await AppleTranscriber.shared.readiness(engine: settings.engine, localeIdentifier: id)
    }

    func installSpeech() async {
        speechDownloadProgress = 0
        try? await AppleTranscriber.shared.installAssets(engine: settings.engine, localeIdentifier: settings.localeIdentifier) { p in
            Task { @MainActor in AppModel.shared.speechDownloadProgress = p }
        }
        speechDownloadProgress = nil
        await checkSpeech()
    }

    // MARK: Library edits

    func addHistory(_ entry: HistoryEntry) {
        if settings.historyRetention != .never { store.appendHistory(entry) }
        history.insert(entry, at: 0)
        stats = UsageStats.compute(history)
    }

    func deleteHistory(_ entry: HistoryEntry, undoManager: UndoManager? = nil) {
        store.deleteHistory(id: entry.id)
        history.removeAll { $0.id == entry.id }
        stats = UsageStats.compute(history)
        offerUndo("Deleted a dictation", undoManager: undoManager) { [weak self] in self?.restoreHistory(entry) }
    }

    private func restoreHistory(_ entry: HistoryEntry) {
        var entry = entry
        if let file = entry.audioFile, !FileManager.default.fileExists(atPath: Paths.audio.appendingPathComponent(file).path) {
            entry.audioFile = nil
        }
        if settings.historyRetention != .never {
            var stored = store.loadHistory()
            stored.append(entry)
            store.rewriteHistory(stored.sorted { $0.date > $1.date })
        }
        history = (history + [entry]).sorted { $0.date > $1.date }
        stats = UsageStats.compute(history)
    }

    func clearHistory() {
        store.clearHistory()
        history = []
        stats = UsageStats.compute([])
    }

    @discardableResult
    func addWord(_ phrase: String, replacement: String? = nil, source: DictionaryEntry.Source = .manual) -> Bool {
        let added = store.addDictionaryEntry(DictionaryEntry(phrase: phrase.trimmed, replacement: replacement?.trimmed.nilIfEmpty, source: source))
        dictionary = store.loadDictionary().sorted { $0.addedAt > $1.addedAt }
        return added
    }

    func updateWord(_ entry: DictionaryEntry) {
        var all = store.loadDictionary()
        if let i = all.firstIndex(where: { $0.id == entry.id }) { all[i] = entry } else { all.append(entry) }
        store.saveDictionary(all)
        dictionary = all.sorted { $0.addedAt > $1.addedAt }
    }

    func removeWord(_ entry: DictionaryEntry, undoManager: UndoManager? = nil) {
        store.removeDictionaryEntry(id: entry.id)
        dictionary.removeAll { $0.id == entry.id }
        offerUndo("Removed \u{201C}\(entry.phrase)\u{201D}", undoManager: undoManager) { [weak self] in self?.updateWord(entry) }
    }

    /// Takes back words the edit watcher just learned, from the bar's "Added to your dictionary" card.
    func forgetLearned(_ words: [String]) {
        for entry in dictionary where entry.source == .learned && words.contains(entry.phrase) {
            store.removeDictionaryEntry(id: entry.id)
        }
        dictionary.removeAll { $0.source == .learned && words.contains($0.phrase) }
    }

    func saveSnippet(_ snippet: Snippet) {
        var all = store.loadSnippets()
        if let i = all.firstIndex(where: { $0.id == snippet.id }) { all[i] = snippet } else { all.append(snippet) }
        store.saveSnippets(all)
        snippets = all.sorted { $0.addedAt > $1.addedAt }
    }

    func removeSnippet(_ snippet: Snippet, undoManager: UndoManager? = nil) {
        let all = store.loadSnippets().filter { $0.id != snippet.id }
        store.saveSnippets(all)
        snippets = all.sorted { $0.addedAt > $1.addedAt }
        offerUndo("Removed the \u{201C}\(snippet.trigger)\u{201D} snippet", undoManager: undoManager) { [weak self] in self?.saveSnippet(snippet) }
    }

    // MARK: Undo

    struct UndoNotice: Identifiable, Equatable {
        let id = UUID()
        let message: String
    }

    private(set) var undoNotice: UndoNotice?
    @ObservationIgnored private var pendingRestores: [UUID: () -> Void] = [:]

    /// Every delete can be taken back for a while: with the notice's Undo button, or with
    /// ⌘Z through the window's undo manager. Whichever comes first restores it once.
    private func offerUndo(_ message: String, undoManager: UndoManager?, restore: @escaping () -> Void) {
        let notice = UndoNotice(message: message)
        pendingRestores[notice.id] = restore
        undoNotice = notice
        undoManager?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { model.undo(notice.id) }
        }
        undoManager?.setActionName(message)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if self?.undoNotice?.id == notice.id { self?.undoNotice = nil }
        }
    }

    func undo(_ id: UUID) {
        pendingRestores.removeValue(forKey: id)?()
        if undoNotice?.id == id { undoNotice = nil }
    }

    func dismissUndo() { undoNotice = nil }
}

extension String {
    var nilIfEmpty: String? { trimmed.isEmpty ? nil : self }
}
