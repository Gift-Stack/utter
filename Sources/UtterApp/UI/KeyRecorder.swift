import AppKit
import SwiftUI
import UtterCore

/// Listens for the next key, or keys held together, while the picker is open.
/// The dictation hotkey is paused meanwhile, so pressing the current key doesn't start a dictation.
@MainActor @Observable
final class KeyListener {
    private(set) var isListening = false
    /// The keys held right now, drawn live as the person presses them.
    private(set) var live: DictationKey?
    private(set) var problem: String?

    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var resignObserver: NSObjectProtocol?
    @ObservationIgnored private var pressed: Set<ModifierKey> = []
    @ObservationIgnored private var onPick: (DictationKey) -> Void = { _ in }
    /// After a key like ⌥ Space is picked, its release is swallowed too, so the hotkey,
    /// back on with the new key, doesn't start a dictation from the key still held down.
    @ObservationIgnored private var finishingKeyCode: UInt16?

    init() {}

    /// A still picture of the picker mid-listen, for snapshots.
    init(showing live: DictationKey?, problem: String?) {
        isListening = true
        self.live = live
        self.problem = problem
    }

    func start(onPick: @escaping (DictationKey) -> Void) {
        guard !isListening else { return }
        self.onPick = onPick
        isListening = true
        problem = nil
        live = nil
        pressed = []
        AppModel.shared.recordingKey = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { [weak self] event in
            self?.handle(event)
            return nil
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        }
    }

    func cancel() {
        guard isListening || monitor != nil else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        monitor = nil
        resignObserver = nil
        finishingKeyCode = nil
        isListening = false
        live = nil
        problem = nil
        AppModel.shared.recordingKey = false
    }

    private func handle(_ event: NSEvent) {
        let held = ModifierKey.held(in: UInt64(event.modifierFlags.rawValue))
        if let finishing = finishingKeyCode {
            if event.type == .keyUp, event.keyCode == finishing { cancel() }
            return
        }
        switch event.type {
        case .flagsChanged:
            if held.isEmpty {
                if !pressed.isEmpty { pick(DictationKey(modifiers: Array(pressed))) }
                pressed = []
                live = nil
            } else {
                pressed.formUnion(held)
                live = DictationKey(modifiers: Array(held))
                problem = nil
            }
        case .keyDown:
            guard !event.isARepeat else { return }
            if event.keyCode == 53, held.isEmpty {
                cancel()
                return
            }
            let name = DictationKey.fixedName(forKeyCode: event.keyCode)
                ?? event.characters(byApplyingModifiers: [])?.uppercased().trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let key = DictationKey(modifiers: Array(held), keyCode: event.keyCode, keyName: name)
            pressed = []
            if pick(key) { finishingKeyCode = event.keyCode }
        default:
            break
        }
    }

    @discardableResult
    private func pick(_ key: DictationKey) -> Bool {
        if let problem = key.problem {
            self.problem = problem
            live = nil
            return false
        }
        onPick(key)
        if key.isModifiersOnly { cancel() } else { live = key }
        return true
    }
}

/// The dictation key, shown as key caps. Click it, press the key or keys you want, let go.
struct KeyRecorder: View {
    var prominent = false
    @State private var app = AppModel.shared
    @State private var listener: KeyListener

    @MainActor
    init(prominent: Bool = false, listener: KeyListener? = nil) {
        self.prominent = prominent
        _listener = State(initialValue: listener ?? KeyListener())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                field
                Button(listener.isListening ? "Cancel" : "Change key") {
                    if listener.isListening { listener.cancel() } else { listen() }
                }
                .buttonStyle(InkButtonStyle(prominent: prominent && !listener.isListening))
            }
            if let note {
                Text(note.text)
                    .font(Typeface.meta)
                    .foregroundStyle(note.isProblem ? Palette.margin : note.isCaution ? Palette.caution : Palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 540, alignment: .leading)
                    .id(note.text)
                    .transition(Motion.reduce ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(Motion.quick, value: listener.isListening)
        .animation(Motion.quick, value: note?.text)
        .onDisappear { listener.cancel() }
    }

    private var field: some View {
        HStack(spacing: 8) {
            if listener.isListening {
                if let live = listener.live {
                    KeyCaps(key: live).transition(.opacity)
                } else {
                    ListeningDot()
                    Text("Press the key or keys you want").font(Typeface.control).foregroundStyle(Palette.inkSoft)
                        .transition(.opacity)
                }
            } else {
                KeyCaps(key: app.settings.trigger)
                    .id(app.settings.trigger)
                    .transition(Motion.reduce ? .opacity : .opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .animation(Motion.quick, value: listener.live)
        .animation(Motion.reveal, value: app.settings.trigger)
        .padding(.horizontal, 10)
        .frame(minWidth: 236, minHeight: 36, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.paperDeep))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(listener.isListening ? Palette.ink : Palette.rule, lineWidth: listener.isListening ? 1.5 : 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture { if !listener.isListening { listen() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(listener.isListening ? "Listening for a key" : "Dictation key, \(app.settings.trigger.label)")
        .accessibilityHint(listener.isListening ? "Press the key or keys you want, or Escape to cancel" : "Click to pick a different key")
        .accessibilityAddTraits(.isButton)
    }

    private struct Note { let text: String; var isProblem = false; var isCaution = false }

    private var note: Note? {
        if listener.isListening {
            if let problem = listener.problem { return Note(text: problem, isProblem: true) }
            return Note(text: "For a combo, hold the keys together, then let go. Esc cancels.")
        }
        if let caution = app.settings.trigger.caution { return Note(text: caution, isCaution: true) }
        return nil
    }

    private func listen() {
        listener.start { key in app.update { $0.trigger = key } }
    }
}

/// A key cap per key, e.g. ⌃ ⌥ or right ⌥.
struct KeyCaps: View {
    let key: DictationKey
    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(key.caps.enumerated()), id: \.offset) { KeyCap(label: $0.element) }
        }
    }
}

private struct ListeningDot: View {
    @State private var dim = false
    var body: some View {
        Circle()
            .fill(Palette.margin)
            .frame(width: 7, height: 7)
            .opacity(dim ? 0.35 : 1)
            .onAppear {
                guard !Motion.reduce else { return }
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { dim = true }
            }
    }
}
