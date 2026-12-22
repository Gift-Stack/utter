import AppKit
import AVFoundation
import Foundation
import UtterCore

/// `utter listen`: dictation without the app. Space starts and stops, the cleaned text is
/// printed and copied to the clipboard. The terminal app is what macOS asks to allow the mic.
@MainActor
final class Listen {
    private let recorder = AudioRecorder()
    private var live: LiveTranscription?
    private var level: Float = 0
    private var levels = [Float](repeating: 0, count: 24)
    private var original = termios()
    private var recording = false
    private var startedAt = Date()
    private var settings = Store.shared.loadSettings()
    private let pipeline = DictationPipeline()
    private let copy: Bool
    private let raw: Bool
    private let once: Bool
    private let only: ProviderID?
    private var context: DictationContext

    init() {
        copy = !flag("--no-copy")
        raw = flag("--raw")
        once = flag("--once")
        only = option("--provider").flatMap(ProviderID.init(rawValue:))
        if let level = option("--level").flatMap(CleanupLevel.init(rawValue:)) { settings.cleanup = level }
        context = parseContext()
        if context.appName == nil { context = DictationContext(appName: "Clipboard") }
    }

    func run() async {
        guard isatty(STDIN_FILENO) == 1 else { fail("utter listen needs an interactive terminal") }
        if AudioRecorder.permission != .authorized {
            print(Term.dim("Asking macOS for microphone access for this terminal..."))
            guard await AudioRecorder.requestPermission() else {
                fail("microphone access was denied. Allow your terminal in System Settings › Privacy & Security › Microphone.")
            }
        }
        let readiness = await AppleTranscriber.shared.readiness(engine: settings.engine, localeIdentifier: settings.localeIdentifier)
        if case .unsupported(let reason) = readiness { fail(reason) }
        if readiness == .needsDownload {
            print(Term.dim("Downloading the on-device speech model (one time)..."))
            try? await AppleTranscriber.shared.installAssets(engine: settings.engine, localeIdentifier: settings.localeIdentifier) { p in
                print("\r  \(Int(p * 100))%", terminator: ""); fflush(stdout)
            }
            print("")
        }
        print(Term.dim("Finding your AI providers..."))
        await ProviderRegistry.shared.detectAll()
        let provider = only ?? ProviderRegistry.shared.preferredProvider(for: settings)
        ProviderRegistry.shared.warmUp(settings: only.map { var s = settings; s.provider = $0.rawValue; return s } ?? settings)
        Task.detached { await AppleTranscriber.shared.preload(engine: self.settings.engine, languages: self.settings.dictationLanguages) }

        print("\(Term.bold("utter listen"))  \(Term.dim("cleanup: \(raw ? "off" : provider?.displayName ?? "basic rules")"))")
        print(Term.dim("  space  start / stop     esc  cancel     q  quit\n"))
        enterRawMode()
        defer { leaveRawMode() }

        recorder.onLevel = { [weak self] value in Task { @MainActor in self?.level = value } }
        render(idle: true)
        var lastRender = Date()
        while true {
            if let key = readKey() {
                switch key {
                case " ", "\r", "\n":
                    if recording { await stop(); if once { return } } else { start() }
                case "\u{1B}":
                    if recording { cancel() }
                case "q", "\u{03}", "\u{04}":
                    if recording { cancel() }
                    print("\r\u{1B}[2K", terminator: "")
                    return
                default: break
                }
            }
            if recording, Date().timeIntervalSince(lastRender) > 0.05 {
                levels.removeFirst()
                levels.append(level)
                render(idle: false)
                lastRender = Date()
            }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
    }

    private func start() {
        let vocab = Store.shared.loadDictionary().map { $0.replacement ?? $0.phrase }
        let audioURL = Paths.audio.appendingPathComponent("cli-\(UUID().uuidString).wav")
        Task {
            do {
                let session = try await AppleTranscriber.shared.start(engine: settings.engine, languages: settings.dictationLanguages, vocabulary: vocab,
                                                                     saveTo: settings.keepAudio ? audioURL : nil, boostQuietSpeech: settings.whisperMode)
                live = session
                recorder.onBuffer = { buffer in session.append(buffer) }
                try recorder.start(deviceUID: settings.microphoneUID)
                recording = true
                startedAt = Date()
                if settings.muteAudioWhileDictating { OutputMuter.mute() }
            } catch {
                line(Term.red("Could not start recording: \(error.localizedDescription)"))
            }
        }
    }

    private func cancel() {
        recorder.stop()
        live?.cancel()
        live = nil
        recording = false
        OutputMuter.restore()
        line(Term.dim("Cancelled."))
        render(idle: true)
    }

    private func stop() async {
        recorder.stop()
        recording = false
        OutputMuter.restore()
        let duration = Date().timeIntervalSince(startedAt)
        guard let session = live else { return }
        live = nil
        print("\r\u{1B}[2K" + Term.dim("  transcribing..."), terminator: ""); fflush(stdout)
        let started = Date()
        let transcript = (try? await session.finish()) ?? ""
        guard !transcript.isEmpty else {
            line(Term.dim("Didn't catch anything."))
            render(idle: true)
            return
        }
        var text = transcript
        var provider = "Raw"
        var ms = Int(Date().timeIntervalSince(started) * 1000)
        if !raw {
            print("\r\u{1B}[2K" + Term.dim("  cleaning up..."), terminator: ""); fflush(stdout)
            let result = await pipeline.clean(transcript, context: context, settings: settings, provider: only)
            text = result.text
            provider = result.provider
            ms = Int(Date().timeIntervalSince(started) * 1000)
            for note in result.notes { line(Term.yellow("note: \(note)")) }
        }
        if copy {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        line(text)
        line(Term.dim("  \(provider) · \(ms) ms\(copy ? " · copied" : "")"))
        if settings.historyRetention != .never {
            Store.shared.appendHistory(HistoryEntry(
                rawText: transcript, finalText: text, appName: "Terminal", bundleID: nil, category: context.category,
                provider: provider, durationSeconds: duration, processingMs: ms, audioFile: session.savedAudioURL?.lastPathComponent))
        }
        render(idle: true)
    }

    // MARK: Drawing

    private func render(idle: Bool) {
        let bars = " ▁▂▃▄▅▆▇█"
        if idle {
            print("\r\u{1B}[2K" + Term.dim("  ○ press space to dictate"), terminator: "")
        } else {
            let wave = levels.map { v -> Character in
                let i = min(bars.count - 1, Int((v * Float(bars.count - 1)).rounded()))
                return bars[bars.index(bars.startIndex, offsetBy: i)]
            }
            let t = Int(Date().timeIntervalSince(startedAt))
            print("\r\u{1B}[2K  " + Term.red("●") + " " + String(wave) + Term.dim(String(format: "  %d:%02d", t / 60, t % 60)), terminator: "")
        }
        fflush(stdout)
    }

    private func line(_ text: String) {
        leaveRawMode()
        print("\r\u{1B}[2K" + text)
        enterRawMode()
    }

    // MARK: Terminal mode

    private var inRawMode = false

    private func enterRawMode() {
        guard !inRawMode else { return }
        tcgetattr(STDIN_FILENO, &original)
        var rawMode = original
        rawMode.c_lflag &= ~tcflag_t(ECHO | ICANON)
        withUnsafeMutablePointer(to: &rawMode.c_cc) { ptr in
            ptr.withMemoryRebound(to: cc_t.self, capacity: Int(NCCS)) { cc in
                cc[Int(VMIN)] = 0
                cc[Int(VTIME)] = 0
            }
        }
        tcsetattr(STDIN_FILENO, TCSANOW, &rawMode)
        print("\u{1B}[?25l", terminator: "")
        inRawMode = true
    }

    private func leaveRawMode() {
        guard inRawMode else { return }
        tcsetattr(STDIN_FILENO, TCSANOW, &original)
        print("\u{1B}[?25h", terminator: "")
        inRawMode = false
    }

    private func readKey() -> Character? {
        var byte: UInt8 = 0
        let n = read(STDIN_FILENO, &byte, 1)
        guard n == 1 else { return nil }
        if byte == 0x1B {
            var rest = [UInt8](repeating: 0, count: 8)
            let extra = read(STDIN_FILENO, &rest, 8)
            if extra > 0 { return nil }
        }
        return Character(UnicodeScalar(byte))
    }
}
