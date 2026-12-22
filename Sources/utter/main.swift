import AppKit
import Foundation
import UtterCore

let store = Store.shared
var args = Array(CommandLine.arguments.dropFirst())

func flag(_ name: String) -> Bool {
    if let i = args.firstIndex(of: name) { args.remove(at: i); return true }
    return false
}

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let value = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return value
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("utter: \(message)\n".utf8))
    exit(1)
}

let help = """
\(Term.bold("utter")) \(UtterVersion.string): voice dictation on the AI subscriptions you already have.

  utter listen            Dictate from this terminal (space to start and stop, result is copied)
  utter doctor            Check the microphone, speech model and every AI provider
  utter providers         List detected AI providers (Claude Code, Codex, API keys, local models)
  utter signin [provider] Sign in to Claude Code, Codex or Antigravity with their own CLI, once
  utter test [provider]   Time a sample cleanup through the chosen provider
  utter clean [text]      Clean up text (or stdin) like a dictation: --app Slack --level medium
  utter transcribe FILE   Transcribe an audio file on-device (--clean to also clean it up)
  utter history [-n 20]   Show recent dictations (--json for machine output)
  utter dict              Personal dictionary: add WORD [--for MISHEARD], remove WORD
  utter snippet           Snippets: add TRIGGER EXPANSION, remove TRIGGER
  utter config            Show settings; set KEY VALUE (provider, cleanup, trigger, language, languages, whisper...)
  utter open              Open the Utter menu bar app

Data lives in \(Paths.root.path)
"""

@MainActor
func run() async {
    guard let command = args.first else { print(help); return }
    args.removeFirst()
    switch command {
    case "help", "-h", "--help": print(help)
    case "version", "--version", "-v": print(UtterVersion.string)
    case "doctor": await doctor()
    case "providers": await providers()
    case "test": await testProvider()
    case "signin", "login": await signIn()
    case "clean": await clean()
    case "transcribe": await transcribe()
    case "history": history()
    case "dict", "dictionary": dictionary()
    case "snippet", "snippets": snippets()
    case "config": config()
    case "listen": await Listen().run()
    case "open": NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Utter.app").existsOr(URL(fileURLWithPath: NSHomeDirectory() + "/Applications/Utter.app")))
    default: fail("unknown command '\(command)'. Run `utter help`.")
    }
}

extension URL {
    func existsOr(_ other: URL) -> URL { FileManager.default.fileExists(atPath: path) ? self : other }
}

// MARK: Commands

func providers() async {
    let json = flag("--json")
    let statuses = await ProviderRegistry.shared.detectAll()
    if json {
        let rows = statuses.map { ["id": $0.id.rawValue, "name": $0.id.displayName, "state": $0.state.label, "detail": $0.state.detail, "model": $0.model ?? ""] }
        print(String(decoding: try! JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted]), as: UTF8.self))
        return
    }
    let settings = store.loadSettings()
    let chain = ProviderRegistry.shared.chain(for: settings)
    print(Term.bold("AI providers") + Term.dim("  (cleanup uses: \(settings.provider == "auto" ? "auto" : settings.provider))"))
    for status in statuses where status.state != .notInstalled {
        let mark: String
        switch status.state {
        case .ready: mark = chain.first == status.id ? Term.green("●") : Term.green("○")
        case .needsSignIn: mark = Term.yellow("○")
        default: mark = Term.dim("○")
        }
        let model = status.model.map { Term.dim(" · \($0)") } ?? ""
        print("  \(mark) \(status.id.displayName.padding(toLength: 20, withPad: " ", startingAt: 0))\(status.state.label)\(model)")
        if !status.state.detail.isEmpty { print("      \(Term.dim(status.state.detail))") }
    }
    let missing = statuses.filter { $0.state == .notInstalled }.map(\.id.displayName)
    if !missing.isEmpty { print(Term.dim("  Not found: \(missing.joined(separator: ", "))")) }
    if let first = chain.first { print("\nDictation cleanup runs on \(Term.bold(first.displayName)) (\(first.billing.prefix(1).lowercased() + first.billing.dropFirst())).") }
    else { print("\nNo AI provider is ready, so Utter will use basic cleanup. Sign in to `claude` or `codex`, or add an API key.") }
}

func doctor() async {
    print(Term.bold("Utter doctor"))
    let settings = store.loadSettings()
    let mic = AudioRecorder.permission
    let micText: String
    switch mic {
    case .authorized: micText = Term.green("allowed")
    case .notDetermined: micText = Term.yellow("not asked yet (run `utter listen`)")
    default: micText = Term.red("denied for this terminal (System Settings › Privacy & Security › Microphone)")
    }
    print("  Microphone       \(micText)")
    let inputs = AudioDevices.inputs()
    if let def = inputs.first(where: \.isDefault) { print("  Input device     \(def.name)") }
    let readiness = await AppleTranscriber.shared.readiness(engine: settings.engine, localeIdentifier: settings.localeIdentifier)
    switch readiness {
    case .ready: print("  Speech model     \(Term.green("ready")) (\(settings.localeIdentifier), on-device)")
    case .needsDownload: print("  Speech model     \(Term.yellow("needs a one-time download")); run `utter listen` or open the app")
    case .unsupported(let r): print("  Speech model     \(Term.red(r))")
    }
    for other in settings.otherLanguages {
        let ready = await AppleTranscriber.shared.readiness(engine: settings.engine, localeIdentifier: other) == .ready
        print("  Also detects     \(other): " + (ready ? Term.green("ready") : Term.yellow("needs a one-time download (open the app's Settings)")))
    }
    if settings.whisperMode { print("  Whisper mode     \(Term.green("on")) (quiet speech is boosted)") }
    print("")
    await providers()
}

func providerNamed(_ name: String) -> ProviderID? {
    let squashed = name.lowercased().replacingOccurrences(of: " ", with: "")
    return ProviderID.allCases.first { $0.rawValue.lowercased() == squashed || $0.displayName.lowercased().replacingOccurrences(of: " ", with: "") == squashed }
}

func signIn() async {
    let wanted = args.first.map { name -> ProviderID in
        guard let id = providerNamed(name) else { fail("unknown provider '\(name)'. Try: claudeCode, codex, antigravity") }
        return id
    }
    let statuses = await ProviderRegistry.shared.detectAll()
    let candidates = statuses.filter { $0.id.signInArguments != nil && $0.executable != nil }
    guard let target = wanted.flatMap({ id in candidates.first { $0.id == id } })
        ?? candidates.first(where: { if case .needsSignIn = $0.state { true } else { false } })
    else {
        if let wanted { fail("\(wanted.displayName) isn't installed, or signs in another way") }
        print("Claude Code, Codex and Antigravity are already signed in (or not installed). Nothing to do.")
        return
    }
    guard let executable = target.executable, let arguments = target.id.signInArguments else { return }
    print(Term.dim("Running \((executable as NSString).lastPathComponent) \(arguments.joined(separator: " ")). Finish in the browser window it opens."))
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.environment = ShellEnvironment.shared.childEnvironment()
    do { try process.run() } catch { fail("couldn't start \(executable): \(error.localizedDescription)") }
    process.waitUntilExit()
    let after = await ProviderRegistry.shared.detect(target.id)
    print("\(target.id.displayName): \(after?.state.label ?? "unknown")")
}

func testProvider() async {
    var settings = store.loadSettings()
    let only = args.first.flatMap { name in ProviderID.allCases.first { $0.rawValue.lowercased() == name.lowercased() || $0.displayName.lowercased().replacingOccurrences(of: " ", with: "") == name.lowercased().replacingOccurrences(of: " ", with: "") } }
    if !args.isEmpty, only == nil { fail("unknown provider '\(args[0])'. Try: \(ProviderID.allCases.map(\.rawValue).joined(separator: ", "))") }
    print(Term.dim("Detecting providers..."))
    await ProviderRegistry.shared.detectAll()
    if let only { settings.provider = only.rawValue }
    let sample = "um so I was thinking we should meet at two, actually no, let's do three on Thursday. can you send the deck to toon day before then"
    let context = DictationContext(appName: "Slack", bundleID: "com.tinyspeck.slackmacgap")
    let pipeline = DictationPipeline()
    if let target = only ?? ProviderRegistry.shared.preferredProvider(for: settings) {
        print(Term.dim("Warming up \(target.displayName)..."))
        await ProviderRegistry.shared.providers[target]?.warmUp(model: ProviderRegistry.shared.model(for: target, settings: settings))
    }
    print("  in : \(sample)")
    let result = await pipeline.clean(sample, context: context, settings: settings, provider: only)
    print("  out: \(Term.bold(result.text))")
    let model = (ProviderRegistry.shared.providers[.codex] as? CodexProvider)?.lastModel.flatMap { result.provider == ProviderID.codex.displayName ? " · \($0)" : nil } ?? ""
    print(Term.dim("  \(result.provider)\(model) in \(result.milliseconds) ms"))
    for note in result.notes { print(Term.yellow("  note: \(note)")) }
    ProviderRegistry.shared.shutdown()
}

func readStdinIfPiped() -> String? {
    guard isatty(STDIN_FILENO) == 0 else { return nil }
    let data = FileHandle.standardInput.readDataToEndOfFile()
    return String(data: data, encoding: .utf8)
}

func parseContext() -> DictationContext {
    let app = option("--app")
    let bundle = option("--bundle")
    let known: [String: String] = ["slack": "com.tinyspeck.slackmacgap", "mail": "com.apple.mail", "messages": "com.apple.MobileSMS",
                                   "whatsapp": "net.whatsapp.WhatsApp", "cursor": "com.todesktop.230313mzl4w4u92", "vscode": "com.microsoft.VSCode",
                                   "terminal": "com.apple.Terminal", "notes": "com.apple.Notes", "xcode": "com.apple.dt.Xcode"]
    return DictationContext(appName: app, bundleID: bundle ?? app.flatMap { known[$0.lowercased()] },
                            textBeforeCursor: option("--before"), textAfterCursor: option("--after"))
}

func clean() async {
    var settings = store.loadSettings()
    if let level = option("--level") {
        guard let l = CleanupLevel(rawValue: level) else { fail("--level must be none, light or medium") }
        settings.cleanup = l
    }
    let providerName = option("--provider")
    let style = option("--style")
    let context = parseContext()
    if let style {
        guard let tone = Tone.allCases.first(where: { $0.rawValue.lowercased() == style.lowercased() || $0.title.lowercased().trimmingCharacters(in: .punctuationCharacters) == style.lowercased() }) else {
            fail("--style must be formal, casual, veryCasual or excited")
        }
        settings.styles[context.category] = tone
    }
    let text = args.isEmpty ? (readStdinIfPiped() ?? "") : args.joined(separator: " ")
    guard !text.trimmed.isEmpty else { fail("nothing to clean. Pass text or pipe it in.") }
    await ProviderRegistry.shared.detectAll()
    let only = providerName.flatMap(ProviderID.init(rawValue:))
    let result = await DictationPipeline().clean(text, context: context, settings: settings, provider: only)
    print(result.text)
    if flag("--verbose") || isatty(STDERR_FILENO) == 1 {
        FileHandle.standardError.write(Data(Term.dim("\(result.provider) · \(result.milliseconds) ms\(result.notes.isEmpty ? "" : " · " + result.notes.joined(separator: "; "))") .appending("\n").data(using: .utf8)!))
    }
    ProviderRegistry.shared.shutdown()
}

func transcribe() async {
    let doClean = flag("--clean")
    let settings = store.loadSettings()
    let engine = option("--engine").flatMap(TranscriptionEngine.init(rawValue:)) ?? settings.engine
    let chosenLanguage = option("--lang")
    let lang = chosenLanguage ?? settings.localeIdentifier
    let languages = chosenLanguage.map { [$0] } ?? settings.dictationLanguages
    guard let path = args.first else { fail("usage: utter transcribe FILE [--clean] [--engine speech|dictation] [--lang en-US]") }
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    guard FileManager.default.fileExists(atPath: url.path) else { fail("no such file: \(path)") }
    if await AppleTranscriber.shared.readiness(engine: engine, localeIdentifier: lang) == .needsDownload {
        FileHandle.standardError.write(Data("Downloading the on-device speech model...\n".utf8))
        try? await AppleTranscriber.shared.installAssets(engine: engine, localeIdentifier: lang)
    }
    let started = Date()
    do {
        let vocab = store.loadDictionary().map { $0.replacement ?? $0.phrase }
        let heard = try await AppleTranscriber.shared.transcribeDetecting(file: url, engine: engine, languages: languages, vocabulary: vocab)
        let raw = heard.text
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        if languages.count > 1 { FileHandle.standardError.write(Data(Term.dim("language: \(heard.localeIdentifier)\n").utf8)) }
        if doClean {
            await ProviderRegistry.shared.detectAll()
            let result = await DictationPipeline().clean(raw, context: parseContext(), settings: settings)
            print(result.text)
            FileHandle.standardError.write(Data(Term.dim("raw: \(raw)\ntranscribed in \(ms) ms · cleaned by \(result.provider) in \(result.milliseconds) ms\n").utf8))
            ProviderRegistry.shared.shutdown()
        } else {
            print(raw)
            FileHandle.standardError.write(Data(Term.dim("transcribed in \(ms) ms\n").utf8))
        }
    } catch {
        fail(error.localizedDescription)
    }
}

func history() {
    let count = Int(option("-n") ?? "20") ?? 20
    let entries = store.loadHistory(limit: count)
    if flag("--json") {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        print(String(decoding: (try? encoder.encode(entries)) ?? Data(), as: UTF8.self))
        return
    }
    if entries.isEmpty { print("No dictations yet."); return }
    let formatter = DateFormatter()
    formatter.dateFormat = "MMM d, HH:mm"
    for e in entries.reversed() {
        let app = e.appName.map { " · \($0)" } ?? ""
        print(Term.dim("\(formatter.string(from: e.date))\(app) · \(e.provider) · \(e.wordCount) words"))
        print("  \(e.finalText.replacingOccurrences(of: "\n", with: "\n  "))")
    }
    let stats = UsageStats.compute(store.loadHistory())
    print(Term.dim("\n\(stats.totalWords) words total · \(stats.averageWPM) wpm · \(stats.currentStreak)-day streak"))
}

func dictionary() {
    let sub = args.first ?? "list"
    if !args.isEmpty { args.removeFirst() }
    switch sub {
    case "list":
        let all = store.loadDictionary()
        if all.isEmpty { print("Your dictionary is empty. Add a word with `utter dict add Tunde`."); return }
        for e in all {
            let rule = e.replacement.map { "\(e.phrase) → \($0)" } ?? e.phrase
            print("  \(rule)\(e.source == .learned ? Term.dim("  (learned)") : "")")
        }
    case "add":
        let misheard = option("--for")
        guard let word = args.first.map({ _ in args.joined(separator: " ") }), !word.isEmpty else { fail("usage: utter dict add WORD [--for MISHEARD]") }
        let entry = misheard.map { DictionaryEntry(phrase: $0, replacement: word) } ?? DictionaryEntry(phrase: word)
        print(store.addDictionaryEntry(entry) ? "Added \(word)." : "\(word) is already in your dictionary.")
    case "remove", "rm":
        let word = args.joined(separator: " ")
        var all = store.loadDictionary()
        let before = all.count
        all.removeAll { $0.phrase.caseInsensitiveCompare(word) == .orderedSame || $0.replacement?.caseInsensitiveCompare(word) == .orderedSame }
        store.saveDictionary(all)
        print(before == all.count ? "\(word) is not in your dictionary." : "Removed \(word).")
    default: fail("usage: utter dict [list|add|remove]")
    }
}

func snippets() {
    let sub = args.first ?? "list"
    if !args.isEmpty { args.removeFirst() }
    switch sub {
    case "list":
        let all = store.loadSnippets()
        if all.isEmpty { print("No snippets yet. Try `utter snippet add \"my calendar link\" https://cal.com/you`."); return }
        for s in all { print("  \(Term.bold(s.trigger))  →  \(s.expansion.replacingOccurrences(of: "\n", with: "⏎"))") }
    case "add":
        guard args.count >= 2 else { fail("usage: utter snippet add TRIGGER EXPANSION") }
        var all = store.loadSnippets()
        all.removeAll { $0.trigger.caseInsensitiveCompare(args[0]) == .orderedSame }
        all.insert(Snippet(trigger: args[0], expansion: args[1...].joined(separator: " ")), at: 0)
        store.saveSnippets(all)
        print("Saying \"\(args[0])\" now types your snippet.")
    case "remove", "rm":
        let trigger = args.joined(separator: " ")
        var all = store.loadSnippets()
        all.removeAll { $0.trigger.caseInsensitiveCompare(trigger) == .orderedSame }
        store.saveSnippets(all)
        print("Removed \(trigger).")
    default: fail("usage: utter snippet [list|add|remove]")
    }
}

func config() {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard args.first == "set" else {
        print(String(decoding: (try? encoder.encode(store.loadSettings())) ?? Data(), as: UTF8.self))
        return
    }
    guard args.count >= 3 else { fail("usage: utter config set KEY VALUE") }
    let key = args[1], value = args[2...].joined(separator: " ")
    var s = store.loadSettings()
    switch key {
    case "provider":
        guard value == "auto" || ProviderID(rawValue: value) != nil else { fail("provider must be auto or one of: \(ProviderID.allCases.map(\.rawValue).joined(separator: ", "))") }
        s.provider = value
    case "model":
        let parts = value.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, ProviderID(rawValue: parts[0]) != nil else { fail("usage: utter config set model PROVIDER MODEL") }
        s.providerModels[parts[0]] = parts[1]
    case "cleanup": guard let v = CleanupLevel(rawValue: value) else { fail("cleanup must be none, light or medium") }; s.cleanup = v
    case "trigger": guard let v = DictationKey(legacyName: value) else { fail("trigger must be fn, rightOption, rightCommand or rightControl. Record any other key in the app's Settings.") }; s.trigger = v
    case "engine": guard let v = TranscriptionEngine(rawValue: value) else { fail("engine must be speech or dictation") }; s.engine = v
    case "language", "locale": s.localeIdentifier = value
    case "languages", "otherLanguages":
        s.otherLanguages = value.lowercased() == "none" ? [] : value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    case "whisper", "whisperMode": s.whisperMode = ["1", "true", "on", "yes"].contains(value.lowercased())
    case "timeout": guard let v = Double(value) else { fail("timeout is seconds") }; s.aiTimeoutSeconds = v
    case "sounds": s.playSounds = ["1", "true", "on", "yes"].contains(value.lowercased())
    case "pressEnter": s.pressEnterCommand = ["1", "true", "on", "yes"].contains(value.lowercased())
    default: fail("unknown key \(key)")
    }
    store.saveSettings(s)
    print("Set \(key) to \(value).")
}

// MARK: Terminal helpers

enum Term {
    static let color = isatty(STDOUT_FILENO) == 1 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil
    static func wrap(_ s: String, _ code: String) -> String { color ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s }
    static func bold(_ s: String) -> String { wrap(s, "1") }
    static func dim(_ s: String) -> String { wrap(s, "2") }
    static func green(_ s: String) -> String { wrap(s, "32") }
    static func yellow(_ s: String) -> String { wrap(s, "33") }
    static func red(_ s: String) -> String { wrap(s, "31") }
}

let done = DispatchSemaphore(value: 0)
Task { @MainActor in
    await run()
    done.signal()
}
while done.wait(timeout: .now()) == .timedOut {
    RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
}
