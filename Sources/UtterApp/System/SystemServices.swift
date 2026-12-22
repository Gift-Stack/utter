import AppKit
import AVFoundation
import ServiceManagement
import UtterCore

enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }
    static var microphone: AVAuthorizationStatus { AudioRecorder.permission }

    static func promptAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    static func openMicrophoneSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    static func openKeyboardSettings() {
        open("x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
    }

    /// What the Globe key does on its own: 0 nothing, 1 input source, 2 emoji, 3 dictation.
    static var globeKeyAction: Int {
        UserDefaults(suiteName: "com.apple.HIToolbox")?.integer(forKey: "AppleFnUsageType") ?? 0
    }

    static var globeKeyConflicts: Bool { globeKeyAction != 0 }

    /// Other dictation apps that are running and usually listen to the fn key too.
    static var otherDictationApps: [String] {
        let known: Set<String> = ["com.electron.wispr-flow", "com.seewillow.WillowMac", "com.superduper.superwhisper", "com.goodsnooze.MacWhisper"]
        let names: Set<String> = ["Wispr Flow", "Willow Voice", "superwhisper", "MacWhisper", "Aqua Voice", "Monologue"]
        let found = NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
            if let id = app.bundleIdentifier, known.contains(id) { return app.localizedName ?? id }
            if let name = app.localizedName, names.contains(name) { return name }
            return nil
        }
        return Array(Set(found)).sorted()
    }

    static var globeKeyActionName: String {
        switch globeKeyAction {
        case 1: "Change Input Source"
        case 2: "Show Emoji & Symbols"
        case 3: "Start Dictation"
        default: "Do Nothing"
        }
    }

    private static func open(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }
}

enum LaunchAtLogin {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Log.info("launch at login: \(error.localizedDescription)")
        }
    }
}

/// Short synthesized cues. Generated at launch so Utter ships no audio files.
@MainActor
enum Sounds {
    enum Cue { case start, stop, cancel, locked }

    private static var cache: [Cue: NSSound] = [:]

    static func play(_ cue: Cue, enabled: Bool) {
        guard enabled else { return }
        let sound = cache[cue] ?? make(cue)
        cache[cue] = sound
        sound?.stop()
        sound?.play()
    }

    private static func make(_ cue: Cue) -> NSSound? {
        let notes: [(frequency: Double, seconds: Double)] = switch cue {
        case .start: [(784, 0.045), (1046, 0.07)]
        case .stop: [(1046, 0.045), (784, 0.07)]
        case .cancel: [(523, 0.06), (392, 0.08)]
        case .locked: [(784, 0.04), (1046, 0.04), (1318, 0.07)]
        }
        let sound = NSSound(data: wav(notes))
        sound?.volume = 0.22
        return sound
    }

    private static func wav(_ notes: [(frequency: Double, seconds: Double)]) -> Data {
        let rate = 44_100.0
        var samples: [Int16] = []
        for note in notes {
            let count = Int(note.seconds * rate)
            for i in 0..<count {
                let t = Double(i) / rate
                let attack = min(1, Double(i) / (0.004 * rate))
                let release = exp(-6 * Double(i) / Double(count))
                let tone = sin(2 * .pi * note.frequency * t) * 0.8 + sin(4 * .pi * note.frequency * t) * 0.12
                samples.append(Int16(max(-1, min(1, tone * attack * release * 0.5)) * Double(Int16.max)))
            }
        }
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36) + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(bytes)
        for s in samples { append(s) }
        return data
    }
}
