import AppKit
import SwiftUI
import UtterCore

struct SettingsView: View {
    @Bindable var navigation: HubNavigation
    @State private var app = AppModel.shared
    @State private var microphones = AudioDevices.inputs()
    @State private var languages: [Locale] = []
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var confirmClear = false

    var body: some View {
        PageScroll {
            PageHeader(title: "Settings")

            SettingGroup(title: "Shortcut") {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Dictation key").font(Typeface.control).foregroundStyle(Palette.ink)
                        Text(app.settings.trigger.isModifiersOnly
                             ? "Hold it to talk, let go to type. Double-tap it, or press it with Space, to keep listening hands-free."
                             : "Hold it to talk, let go to type. Double-tap it to keep listening hands-free.")
                            .font(Typeface.meta).foregroundStyle(Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
                    }
                    KeyRecorder()
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                if app.settings.trigger == .fn, Permissions.globeKeyConflicts {
                    SettingRow(title: "Your Globe key also opens \(Permissions.globeKeyActionName)",
                               detail: "Set \u{201C}Press Globe key to\u{201D} to Do Nothing so only Utter answers it.") {
                        Button("Open Keyboard Settings") { Permissions.openKeyboardSettings() }.buttonStyle(InkButtonStyle())
                    }
                }
                SettingRow(title: "Command mode", detail: "Hold the key with Control and say what to do with the selected text, or ask a question.") {
                    Toggle("", isOn: bind(\.commandMode)).toggleStyle(.switch).labelsHidden()
                }
                SettingRow(title: "Rewrite shortcuts", detail: "⌥1 polishes the selected text. ⌥2 turns it into a clear prompt for an AI.") {
                    Toggle("", isOn: bind(\.transformShortcuts)).toggleStyle(.switch).labelsHidden()
                }
                SettingRow(title: "Say \u{201C}press enter\u{201D} to send", detail: "Ending with \u{201C}press enter\u{201D} types your words and presses Return.") {
                    Toggle("", isOn: bind(\.pressEnterCommand)).toggleStyle(.switch).labelsHidden()
                }
            }

            SettingGroup(title: "Microphone and language") {
                SettingRow(title: "Microphone") {
                    Picker("Microphone", selection: bind(\.microphoneUID)) {
                        Text("System default").tag(String?.none)
                        ForEach(microphones) { Text($0.name).tag(Optional($0.uid)) }
                    }
                    .labelsHidden().frame(width: 270)
                }
                SettingRow(title: "Language") {
                    Picker("Language", selection: bind(\.localeIdentifier)) {
                        if !languages.contains(where: { $0.identifier == app.settings.localeIdentifier }) {
                            Text(name(app.settings.localeIdentifier) + " (this Mac)").tag(app.settings.localeIdentifier)
                        }
                        ForEach(languages, id: \.identifier) { Text(name($0.identifier)).tag($0.identifier) }
                    }
                    .labelsHidden().frame(width: 270)
                }
                SettingRow(title: "Other languages", detail: "Speak any of them and Utter writes in the one you used.") {
                    Menu {
                        ForEach(addableLanguages, id: \.identifier) { locale in
                            Button(name(locale.identifier)) {
                                withAnimation(Motion.reveal) { app.addLanguage(locale.identifier) }
                                Task { await app.prepareLanguage(locale.identifier) }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text("Add a language")
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(InkButtonStyle())
                    .fixedSize()
                    .disabled(addableLanguages.isEmpty)
                }
                ForEach(app.settings.otherLanguages, id: \.self) { id in
                    SettingRow(title: name(id), detail: languageDetail(id)) {
                        HStack(spacing: 10) {
                            if let progress = app.otherSpeechProgress[id] {
                                ProgressView(value: progress).frame(width: 90)
                            } else if app.otherSpeechReady[id] == .needsDownload {
                                Button("Download") { Task { await app.installLanguage(id) } }.buttonStyle(InkButtonStyle(prominent: true))
                            }
                            Button {
                                withAnimation(Motion.reveal) { app.removeLanguage(id) }
                            } label: {
                                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                            }
                            .buttonStyle(InkButtonStyle())
                            .help("Stop listening for \(name(id))")
                            .accessibilityLabel("Remove \(name(id))")
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
                SettingRow(title: "Speech model", detail: speechDetail) {
                    Picker("Speech model", selection: bind(\.engine)) {
                        ForEach(TranscriptionEngine.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().frame(width: 270)
                }
                if app.speechReady == .needsDownload {
                    SettingRow(title: "This language needs a one-time download", detail: "Apple's speech model runs on this Mac, so dictation works offline once it's installed.") {
                        if let progress = app.speechDownloadProgress {
                            ProgressView(value: progress).frame(width: 120)
                        } else {
                            Button("Download") { Task { await app.installSpeech() } }.buttonStyle(InkButtonStyle(prominent: true))
                        }
                    }
                }
            }

            SettingGroup(title: "While you dictate") {
                SettingRow(title: "Play sounds", detail: "A soft tone when Utter starts and stops listening.") {
                    Toggle("", isOn: bind(\.playSounds)).toggleStyle(.switch).labelsHidden()
                }
                SettingRow(title: "Mute other audio", detail: "Silences music and videos while you talk.") {
                    Toggle("", isOn: bind(\.muteAudioWhileDictating)).toggleStyle(.switch).labelsHidden()
                }
                SettingRow(title: "Whisper mode", detail: "Boosts soft speech so you can dictate quietly.") {
                    Toggle("", isOn: bind(\.whisperMode)).toggleStyle(.switch).labelsHidden()
                }
                SettingRow(title: "Show the bar when idle", detail: "A small handle at the bottom of the screen. Click it to dictate hands-free.") {
                    Toggle("", isOn: bind(\.showBarWhenIdle)).toggleStyle(.switch).labelsHidden()
                }
            }

            SettingGroup(title: "Context") {
                SettingRow(title: "Read names on screen", detail: "Spells names the way the open window spells them. Nothing is stored.") {
                    Toggle("", isOn: bind(\.useScreenContext)).toggleStyle(.switch).labelsHidden()
                }
                SettingRow(title: "Learn from my corrections", detail: "When you retype a word right after dictating, add it to your dictionary.") {
                    Toggle("", isOn: bind(\.learnFromEdits)).toggleStyle(.switch).labelsHidden()
                }
                SettingRow(title: "Tag files in code editors", detail: "In Cursor, VS Code and Windsurf, \u{201C}index dot ts\u{201D} becomes @index.ts.") {
                    Toggle("", isOn: bind(\.fileTagging)).toggleStyle(.switch).labelsHidden()
                }
                SettingRow(title: "Give the AI up to", detail: "If cleanup takes longer, Utter types its basic cleanup instead.") {
                    Picker("Timeout", selection: bind(\.aiTimeoutSeconds)) {
                        ForEach([4.0, 6, 8, 12, 20], id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                    }
                    .labelsHidden().frame(width: 150)
                }
            }

            SettingGroup(title: "Privacy and history") {
                SettingRow(title: "Keep history", detail: "Dictations are stored only on this Mac.") {
                    Picker("Keep history", selection: bind(\.historyRetention)) {
                        ForEach(HistoryRetention.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().frame(width: 150)
                }
                SettingRow(title: "Keep recordings", detail: "Saves the audio of your last 100 dictations so you can check them.") {
                    Toggle("", isOn: bind(\.keepAudio)).toggleStyle(.switch).labelsHidden()
                }
                SettingRow(title: "Your data", detail: Paths.root.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) {
                    HStack(spacing: 8) {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Paths.root]) }.buttonStyle(InkButtonStyle())
                        Button("Clear history") { confirmClear = true }.buttonStyle(InkButtonStyle())
                    }
                }
            }

            SettingGroup(title: "System") {
                SettingRow(title: "Open at login") {
                    Toggle("", isOn: $launchAtLogin).toggleStyle(.switch).labelsHidden()
                        .onChange(of: launchAtLogin) { _, on in LaunchAtLogin.set(on); launchAtLogin = LaunchAtLogin.isEnabled }
                }
                SettingRow(title: "Accessibility", detail: "Lets Utter hear the dictation key and type into other apps.") {
                    permission(app.accessibilityGranted) { Permissions.promptAccessibility(); Permissions.openAccessibilitySettings() }
                }
                SettingRow(title: "Microphone access") {
                    permission(app.microphoneGranted) {
                        Task {
                            if Permissions.microphone == .notDetermined { _ = await AudioRecorder.requestPermission() } else { Permissions.openMicrophoneSettings() }
                            app.refreshPermissions()
                        }
                    }
                }
                SettingRow(title: "Terminal", detail: "Run utter in Terminal to dictate, clean text or check your setup without the app.") {
                    Text("Version \(UtterVersion.string)").font(Typeface.meta).foregroundStyle(Palette.inkSoft)
                }
            }
        }
        .task {
            languages = await AppleTranscriber.supportedLanguages().sorted { name($0.identifier) < name($1.identifier) }
            await app.checkSpeech()
            await app.checkOtherLanguages()
        }
        .onChange(of: app.settings.localeIdentifier) { Task { await app.checkSpeech() } }
        .onChange(of: app.settings.engine) { Task { await app.checkSpeech(); await app.checkOtherLanguages() } }
        .confirmationDialog("Clear all of your dictation history?", isPresented: $confirmClear) {
            Button("Clear history", role: .destructive) { app.clearHistory() }
        } message: {
            Text("This deletes every saved dictation and recording on this Mac. It can't be undone.")
        }
    }

    private var speechDetail: String {
        switch app.speechReady {
        case .ready: "Installed and running on this Mac"
        case .needsDownload: "Needs a download for this language"
        case .unsupported(let reason): reason
        case nil: "Checking…"
        }
    }

    /// One entry per language not already chosen, so the menu never offers a second accent of a language Utter already hears.
    private var addableLanguages: [Locale] {
        let taken = Set(app.settings.dictationLanguages.compactMap { Locale(identifier: $0).language.languageCode?.identifier })
        return languages.filter { locale in
            guard let code = locale.language.languageCode?.identifier else { return false }
            return !taken.contains(code)
        }
    }

    private func languageDetail(_ id: String) -> String {
        if app.otherSpeechProgress[id] != nil { return "Downloading its speech model…" }
        switch app.otherSpeechReady[id] {
        case .ready: return "Ready"
        case .needsDownload: return "Needs a one-time download"
        case .unsupported(let reason): return reason
        case nil: return "Checking…"
        }
    }

    private func name(_ identifier: String) -> String {
        let base = identifier.split(separator: "@").first.map(String.init) ?? identifier
        return Locale.current.localizedString(forIdentifier: base) ?? base
    }

    private func bind<T>(_ key: WritableKeyPath<UtterCore.Settings, T>) -> Binding<T> {
        Binding(get: { app.settings[keyPath: key] }, set: { value in app.update { $0[keyPath: key] = value } })
    }

    @ViewBuilder private func permission(_ granted: Bool, action: @escaping () -> Void) -> some View {
        if granted {
            HStack(spacing: 5) {
                Circle().fill(Palette.ready).frame(width: 6, height: 6)
                Text("Allowed").font(Typeface.meta).foregroundStyle(Palette.ready)
            }
        } else {
            Button("Allow", action: action).buttonStyle(InkButtonStyle(prominent: true))
        }
    }
}
