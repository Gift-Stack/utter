import AppKit
import AVFoundation
import UtterCore

/// One real dictation, end to end, into whatever app is in front: presses the dictation
/// key through the same event tap a person's key goes through, plays an audio file in
/// place of the microphone, lets go, then reads back what landed in the focused field.
/// Launch it with `open -n Utter.app --args --self-test <audio> --expect-app <bundle id> [--trigger rightOption] [--hands-free]`;
/// started from a terminal instead, macOS would judge the terminal's permissions, not Utter's.
@MainActor
enum SelfTest {
    static var audio: URL?
    static var trigger: TriggerKey = .rightOption
    static var handsFree = false
    static var expectedApp: String?
    static var targetPID: pid_t?

    static var isActive: Bool { audio != nil }

    static func configure(arguments: [String]) {
        guard let flag = arguments.firstIndex(of: "--self-test"), arguments.count > flag + 1 else { return }
        let url = URL(fileURLWithPath: (arguments[flag + 1] as NSString).expandingTildeInPath)
        audio = url
        AudioRecorder.inputFile = url
        if let t = arguments.firstIndex(of: "--trigger"), arguments.count > t + 1, let key = TriggerKey(rawValue: arguments[t + 1]) {
            trigger = key
        }
        handsFree = arguments.contains("--hands-free")
        if let e = arguments.firstIndex(of: "--expect-app"), arguments.count > e + 1 { expectedApp = arguments[e + 1] }
        AppModel.shared.update {
            $0.trigger = trigger
            $0.onboarded = true
        }
    }

    static func run() async {
        let app = AppModel.shared
        var report: [String: Any] = ["trigger": trigger.rawValue, "mode": handsFree ? "hands-free" : "hold"]

        let ready = Date().addingTimeInterval(30)
        while !(app.hotkeyActive && !app.statuses.isEmpty), Date() < ready { try? await Task.sleep(for: .milliseconds(200)) }
        report["accessibility"] = app.accessibilityGranted
        report["provider"] = app.statuses.first(where: { $0.state.isReady })?.id.rawValue ?? "none"
        guard app.hotkeyActive else { finish(report, ok: false, "The event tap isn't running, so Utter can't see the key. Accessibility isn't granted to Utter.") }
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else {
            finish(report, ok: false, "No other app is in front to type into.")
        }
        report["targetApp"] = front.localizedName ?? front.bundleIdentifier ?? "?"
        guard let expectedApp, front.bundleIdentifier == expectedApp else {
            finish(report, ok: false, "\(report["targetApp"] ?? "?") is in front, not \(expectedApp ?? "the app named with --expect-app"). Nothing was pressed.")
        }
        targetPID = front.processIdentifier
        let fieldBefore = focusedValue(pid: front.processIdentifier) ?? ""
        let clipboardBefore = NSPasteboard.general.string(forType: .string)
        let historyBefore = app.history.count
        let seconds = audio.flatMap { try? AVAudioFile(forReading: $0) }.map { Double($0.length) / $0.fileFormat.sampleRate } ?? 3

        let keyStart = Date()
        if handsFree {
            press(trigger, down: true); press(trigger, down: false)
            try? await Task.sleep(for: .milliseconds(120))
            press(trigger, down: true); press(trigger, down: false)
            try? await Task.sleep(for: .seconds(seconds + 0.4))
            press(trigger, down: true); press(trigger, down: false)
        } else {
            press(trigger, down: true)
            try? await Task.sleep(for: .milliseconds(300))
            report["listeningAfterPress"] = DictationController.shared.state == .listening
            try? await Task.sleep(for: .seconds(seconds + 0.1))
            if !targetStillInFront {
                DictationController.shared.handle(.cancel)
                press(trigger, down: false)
                finish(report, ok: false, "Another app came to the front while listening, so the dictation was cancelled.")
            }
            press(trigger, down: false)
        }
        let released = Date()

        while app.history.count == historyBefore, Date().timeIntervalSince(released) < 45 { try? await Task.sleep(for: .milliseconds(50)) }
        guard app.history.count > historyBefore, let entry = app.history.first else {
            finish(report, ok: false, "No dictation came out of it. Controller state: \(DictationController.shared.state).")
        }
        report["releaseToTextMs"] = Int(Date().timeIntervalSince(released) * 1000)
        report["heard"] = entry.rawText
        report["typed"] = entry.finalText
        report["cleanedBy"] = entry.provider
        report["heldSeconds"] = (released.timeIntervalSince(keyStart) * 10).rounded() / 10

        try? await Task.sleep(for: .seconds(1.5))
        let fieldAfter = focusedValue(pid: front.processIdentifier) ?? ""
        let inserted = fieldAfter.count > fieldBefore.count && fieldAfter.contains(entry.finalText.trimmed)
        report["fieldNow"] = fieldAfter
        report["clipboardRestored"] = NSPasteboard.general.string(forType: .string) == clipboardBefore
        finish(report, ok: inserted, inserted ? nil : "The text didn't show up in \(report["targetApp"] ?? "the app")'s focused field.")
    }

    /// The self-test only ever types into the app it was pointed at. If someone switches
    /// apps mid-test, the text goes to a card instead of into their app.
    static var targetStillInFront: Bool {
        guard let targetPID else { return false }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID
    }

    /// Opens the real microphone for a moment through the same recorder dictation uses and
    /// reports what arrived. Nothing is kept: only buffer counts and the loudest level.
    static func micCheck() async {
        let recorder = AudioRecorder()
        let lock = NSLock()
        nonisolated(unsafe) var buffers = 0
        nonisolated(unsafe) var format = ""
        recorder.onBuffer = { buffer in
            lock.withLock {
                buffers += 1
                if format.isEmpty { format = "\(Int(buffer.format.sampleRate)) Hz, \(buffer.format.channelCount) ch" }
            }
        }
        var report: [String: Any] = ["permission": AudioRecorder.permission == .authorized ? "granted" : "\(AudioRecorder.permission.rawValue)"]
        do {
            try recorder.start(deviceUID: AppModel.shared.settings.microphoneUID)
        } catch {
            finish(report, ok: false, "The microphone didn't start: \(error.localizedDescription)")
        }
        try? await Task.sleep(for: .seconds(1.5))
        recorder.stop()
        lock.withLock {
            report["buffers"] = buffers
            report["format"] = format
        }
        report["peakLevel"] = (Double(recorder.peakLevel) * 100).rounded() / 100
        let got = (report["buffers"] as? Int ?? 0) > 10
        finish(report, ok: got, got ? nil : "The microphone opened but sent no audio.")
    }

    private static func press(_ key: TriggerKey, down: Bool) {
        let source = CGEventSource(stateID: .privateState)
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key.keyCode), keyDown: down) else { return }
        event.type = .flagsChanged
        let pressed: UInt64 = switch key {
        case .fn: CGEventFlags.maskSecondaryFn.rawValue
        case .rightOption: CGEventFlags.maskAlternate.rawValue | 0x40
        case .rightCommand: CGEventFlags.maskCommand.rawValue | 0x10
        case .rightControl: CGEventFlags.maskControl.rawValue | 0x2000
        }
        event.flags = CGEventFlags(rawValue: 0x100 | (down ? pressed : 0))
        event.post(tap: .cghidEventTap)
    }

    private static func focusedValue(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success, let focused else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXValueAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func finish(_ report: [String: Any], ok: Bool, _ problem: String? = nil) -> Never {
        var report = report
        report["passed"] = ok
        if let problem { report["problem"] = problem }
        let data = (try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        FileHandle.standardOutput.write(data + Data("\n".utf8))
        Log.info("self-test \(ok ? "passed" : "failed"): \(problem ?? "typed into \(report["targetApp"] ?? "?")")")
        exit(ok ? 0 : 1)
    }
}
