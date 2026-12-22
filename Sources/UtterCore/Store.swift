import Foundation

extension AppCategory: CodingKeyRepresentable {}

public enum Paths {
    public static var root: URL {
        if let override = ProcessInfo.processInfo.environment["UTTER_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Utter", isDirectory: true)
    }

    public static var settings: URL { root.appendingPathComponent("settings.json") }
    public static var dictionary: URL { root.appendingPathComponent("dictionary.json") }
    public static var snippets: URL { root.appendingPathComponent("snippets.json") }
    public static var history: URL { root.appendingPathComponent("history.jsonl") }
    public static var audio: URL { root.appendingPathComponent("audio", isDirectory: true) }
    public static var workdir: URL { root.appendingPathComponent("workdir", isDirectory: true) }
    public static var log: URL { root.appendingPathComponent("utter.log") }

    public static func ensure() {
        for dir in [root, audio, workdir] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

/// JSON-file persistence shared by the menu bar app and the CLI. Files are small and
/// rewritten atomically, so both processes can edit them without a database.
public final class Store: @unchecked Sendable {
    public static let shared = Store()

    private let lock = NSLock()
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let lineEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public init() { Paths.ensure() }

    // MARK: Settings

    public func loadSettings() -> Settings {
        read(Settings.self, from: Paths.settings) ?? Settings()
    }

    public func saveSettings(_ settings: Settings) {
        write(settings, to: Paths.settings)
    }

    public func updateSettings(_ change: (inout Settings) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var s = read(Settings.self, from: Paths.settings) ?? Settings()
        change(&s)
        write(s, to: Paths.settings)
    }

    // MARK: Dictionary

    public func loadDictionary() -> [DictionaryEntry] {
        read([DictionaryEntry].self, from: Paths.dictionary) ?? []
    }

    public func saveDictionary(_ entries: [DictionaryEntry]) {
        write(entries, to: Paths.dictionary)
    }

    @discardableResult
    public func addDictionaryEntry(_ entry: DictionaryEntry) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var all = read([DictionaryEntry].self, from: Paths.dictionary) ?? []
        if all.contains(where: { $0.phrase.caseInsensitiveCompare(entry.phrase) == .orderedSame && $0.replacement == entry.replacement }) {
            return false
        }
        all.insert(entry, at: 0)
        write(all, to: Paths.dictionary)
        return true
    }

    public func removeDictionaryEntry(id: UUID) {
        lock.lock(); defer { lock.unlock() }
        var all = read([DictionaryEntry].self, from: Paths.dictionary) ?? []
        all.removeAll { $0.id == id }
        write(all, to: Paths.dictionary)
    }

    // MARK: Snippets

    public func loadSnippets() -> [Snippet] {
        read([Snippet].self, from: Paths.snippets) ?? []
    }

    public func saveSnippets(_ snippets: [Snippet]) {
        write(snippets, to: Paths.snippets)
    }

    // MARK: History

    public func appendHistory(_ entry: HistoryEntry) {
        lock.lock(); defer { lock.unlock() }
        guard var data = try? lineEncoder.encode(entry) else { return }
        data.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: Paths.history) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: Paths.history, options: .atomic)
        }
    }

    /// Newest first.
    public func loadHistory(limit: Int? = nil) -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: Paths.history) else { return [] }
        var out: [HistoryEntry] = []
        for line in data.split(separator: 0x0A) where !line.isEmpty {
            if let entry = try? decoder.decode(HistoryEntry.self, from: Data(line)) { out.append(entry) }
        }
        out.reverse()
        if let limit { return Array(out.prefix(limit)) }
        return out
    }

    public func rewriteHistory(_ entries: [HistoryEntry]) {
        lock.lock(); defer { lock.unlock() }
        var data = Data()
        for entry in entries.reversed() {
            if let line = try? lineEncoder.encode(entry) {
                data.append(line)
                data.append(0x0A)
            }
        }
        try? data.write(to: Paths.history, options: .atomic)
    }

    public func deleteHistory(id: UUID) {
        var all = loadHistory()
        if let entry = all.first(where: { $0.id == id }), let file = entry.audioFile {
            try? FileManager.default.removeItem(at: Paths.audio.appendingPathComponent(file))
        }
        all.removeAll { $0.id == id }
        rewriteHistory(all)
    }

    public func clearHistory() {
        rewriteHistory([])
        if let files = try? FileManager.default.contentsOfDirectory(at: Paths.audio, includingPropertiesForKeys: nil) {
            files.forEach { try? FileManager.default.removeItem(at: $0) }
        }
    }

    /// Drops entries and audio older than the retention window, and caps kept audio.
    public func applyRetention(_ retention: HistoryRetention, maxAudioFiles: Int = 100) {
        var all = loadHistory()
        let before = all.count
        if let maxAge = retention.maxAge {
            let cutoff = Date().addingTimeInterval(-maxAge)
            for entry in all where entry.date < cutoff {
                if let file = entry.audioFile { try? FileManager.default.removeItem(at: Paths.audio.appendingPathComponent(file)) }
            }
            all.removeAll { $0.date < cutoff }
        }
        var keptAudio = 0
        for index in all.indices {
            guard let file = all[index].audioFile else { continue }
            keptAudio += 1
            if keptAudio > maxAudioFiles {
                try? FileManager.default.removeItem(at: Paths.audio.appendingPathComponent(file))
                all[index].audioFile = nil
            }
        }
        if all.count != before || keptAudio > maxAudioFiles { rewriteHistory(all) }
    }

    // MARK: Files

    private func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// Watches the data folder so the app picks up edits made from the CLI.
public final class StoreWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var fd: Int32 = -1

    public init(onChange: @escaping () -> Void) {
        fd = open(Paths.root.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler(handler: onChange)
        let fd = fd
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    deinit { source?.cancel() }
}

public enum Log {
    private static let queue = DispatchQueue(label: "utter.log")

    public static func info(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        queue.async {
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: Paths.log) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            } else {
                try? data.write(to: Paths.log)
            }
        }
    }
}
