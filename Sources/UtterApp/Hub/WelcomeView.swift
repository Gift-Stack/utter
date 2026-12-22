import SwiftUI
import UtterCore

/// First run: the two permissions, the dictation key, the AI it found, and a place to try it.
struct WelcomeView: View {
    @Bindable var navigation: HubNavigation
    @State private var app = AppModel.shared
    @State private var practice = ""
    @State private var poll: Timer?
    @State private var otherApps = Permissions.otherDictationApps
    @State private var globeConflict = Permissions.globeKeyConflicts

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 10) {
                Text("Talk instead of typing").font(Typeface.serif(34)).foregroundStyle(Palette.ink)
                Text("Hold a key in any app, say what you mean, and let go. Utter writes it down the way you'd have typed it, using the AI you already pay for.")
                    .font(Typeface.prose).lineSpacing(5).foregroundStyle(Palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 540, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 0) {
                Step(done: app.microphoneGranted, title: "Let Utter hear you",
                     detail: "Speech is turned into text on this Mac. Audio never leaves it.") {
                    Button("Allow microphone") {
                        Task {
                            if Permissions.microphone == .notDetermined { _ = await AudioRecorder.requestPermission() } else { Permissions.openMicrophoneSettings() }
                            app.refreshPermissions()
                        }
                    }
                    .buttonStyle(InkButtonStyle(prominent: nextStep == 0))
                }
                Step(done: app.accessibilityGranted, title: "Let Utter type for you",
                     detail: "Accessibility access lets Utter notice the dictation key and paste into the app you're using. Turn on Utter in the list that opens.") {
                    Button("Open Accessibility settings") {
                        Permissions.promptAccessibility()
                        Permissions.openAccessibilitySettings()
                    }
                    .buttonStyle(InkButtonStyle(prominent: nextStep == 1))
                }
                Step(done: keyIsFree, title: "Pick your dictation key", detail: keyDetail, keepsAction: true) {
                    VStack(alignment: .leading, spacing: 12) {
                        KeyRecorder(prominent: nextStep == 2 && !otherApps.isEmpty)
                        if app.settings.trigger == .fn, globeConflict, otherApps.isEmpty {
                            Button("Open Keyboard settings") { Permissions.openKeyboardSettings() }
                                .buttonStyle(InkButtonStyle(prominent: nextStep == 2))
                                .transition(.opacity)
                        }
                    }
                    .animation(Motion.quick, value: app.settings.trigger)
                }
                Step(done: app.activeProvider != nil && app.activeProvider != .appleIntelligence, title: "Bring your own AI", detail: providerDetail) {
                    Button("See AI options") { navigation.page = .ai }.buttonStyle(InkButtonStyle())
                }
                .overlay(alignment: .topTrailing) { providerMarks.padding(.top, 16) }
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Try it here. Click in the box, hold").font(Typeface.serif(15, weight: .bold))
                    KeyCaps(key: app.settings.trigger)
                    Text("and talk.").font(Typeface.serif(15, weight: .bold))
                }
                .foregroundStyle(Palette.ink)
                PaperEditor(placeholder: "Try: \u{201C}um, can we move standup to ten, actually no, ten thirty\u{201D}", text: $practice)
                    .frame(height: 110)
                HStack {
                    Text(nextStep == nil ? "You can change all of this later in Settings." : "Utter can't type for you until the steps above are done.")
                        .font(Typeface.meta).foregroundStyle(Palette.inkSoft)
                    Spacer()
                    Button(nextStep == nil ? "Start dictating" : "Finish later") {
                        app.update { $0.onboarded = true }
                        navigation.page = .home
                    }
                    .buttonStyle(InkButtonStyle(prominent: nextStep == nil))
                }
            }
        }
        .onAppear {
            poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                Task { @MainActor in
                    AppModel.shared.refreshPermissions()
                    otherApps = Permissions.otherDictationApps
                    globeConflict = Permissions.globeKeyConflicts
                }
            }
        }
        .onDisappear { poll?.invalidate() }
        .task { if app.statuses.isEmpty { await app.detectProviders() } }
    }

    /// The first step still to do, so only its button is the loud one.
    private var nextStep: Int? {
        [app.microphoneGranted, app.accessibilityGranted, keyIsFree].firstIndex(of: false)
    }

    private var keyIsFree: Bool {
        app.settings.trigger != .fn || (otherApps.isEmpty && !globeConflict)
    }

    private var keyDetail: String {
        switch app.settings.trigger {
        case .fn where !otherApps.isEmpty:
            let names = otherApps.count == 1 ? otherApps[0] : otherApps.dropLast().joined(separator: ", ") + " and " + otherApps.last!
            return "\(names) \(otherApps.count == 1 ? "is" : "are") running and probably listen\(otherApps.count == 1 ? "s" : "") to fn too, so both would start at once. Click Change key and press another one, like right\u{00A0}⌥, or change the key in \(otherApps.count == 1 ? "that app" : "those apps")."
        case .fn where globeConflict:
            return "Right now fn also opens \(Permissions.globeKeyActionName). In Keyboard settings, set \u{201C}Press Globe key to\u{201D} to Do Nothing, or click Change key and press another one."
        case .fn:
            return "Hold fn to talk. To use another key or a combo, click Change key and press it."
        default:
            let key = app.settings.trigger
            if key.modifiers.count == 1, key.isModifiersOnly, let only = key.modifiers.first, only.isRightHand {
                return "Hold \(key.label.replacingOccurrences(of: " ", with: "\u{00A0}")) to talk. Left \(only.family.symbol) still works as usual."
            }
            return "Hold \(key.label) to talk. To use another key or a combo, click Change key and press it."
        }
    }

    private var providerDetail: String {
        let ready = app.statuses.filter { $0.state.isReady && $0.id != .appleIntelligence }.map(\.id.displayName)
        if ready.isEmpty {
            return app.detecting ? "Looking for Claude Code, Codex and others on this Mac…"
                : "No AI tool is signed in yet. Sign in to Claude Code or Codex in Terminal, or add an API key. Until then Utter uses its basic cleanup."
        }
        let list = ready.count == 1 ? ready[0] : ready.dropLast().joined(separator: ", ") + " and " + ready.last!
        return "Found \(list). Cleanup runs on \(app.activeProvider?.displayName ?? list) with no new sign-up."
    }

    private var providerMarks: some View {
        HStack(spacing: -6) {
            ForEach(app.statuses.filter { $0.state.isReady && $0.id != .appleIntelligence }.map(\.id), id: \.self) { id in
                ProviderMark(id: id, size: 26)
            }
        }
    }
}

private struct Step<Action: View>: View {
    let done: Bool
    let title: String
    let detail: String
    var keepsAction = false
    @ViewBuilder var action: Action

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle().strokeBorder(done ? Palette.ready : Palette.rule, lineWidth: 1.5)
                if done {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.ready)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: 22, height: 22)
            .animation(Motion.reveal, value: done)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(Typeface.serif(17, weight: .bold)).foregroundStyle(Palette.ink)
                Text(detail).font(Typeface.control).lineSpacing(2).foregroundStyle(Palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 470, alignment: .leading)
                if !done || keepsAction { action.padding(.top, 4).transition(.opacity) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 16)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.rule).frame(height: 1) }
        .animation(Motion.reveal, value: done)
    }
}
