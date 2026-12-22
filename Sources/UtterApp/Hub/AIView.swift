import SwiftUI
import UtterCore

extension ProviderID {
    var apiKeyName: String? {
        switch self {
        case .anthropicAPI: "ANTHROPIC_API_KEY"
        case .openAIAPI: "OPENAI_API_KEY"
        case .groqAPI: "GROQ_API_KEY"
        case .geminiAPI: "GEMINI_API_KEY"
        case .openRouterAPI: "OPENROUTER_API_KEY"
        default: nil
        }
    }

    var setupHint: String {
        switch self {
        case .claudeCode: "Install Claude Code, then run claude once in Terminal and sign in."
        case .codex: "Install the Codex CLI, then run codex login once in Terminal."
        case .antigravity: "Install the Antigravity CLI and sign in with your Google account."
        case .geminiCLI: "Google no longer signs personal accounts in to Gemini CLI. Add a Gemini API key below instead."
        case .ollama: "Install Ollama and pull a small model, such as llama3.2."
        case .lmStudio: "Open LM Studio, load a model and start its local server."
        case .appleIntelligence: "Turn on Apple Intelligence in System Settings."
        default: "Paste an API key to use it."
        }
    }
}

struct AIView: View {
    @State private var app = AppModel.shared
    @State private var testing: ProviderID?
    @State private var results: [ProviderID: String] = [:]

    @State private var showingMore = false

    private let order: [ProviderID] = [.claudeCode, .codex, .antigravity, .geminiCLI, .anthropicAPI, .openAIAPI, .geminiAPI, .groqAPI,
                                       .openRouterAPI, .ollama, .lmStudio, .appleIntelligence]

    /// Found on this Mac, ready ones first. The rest wait behind "More ways".
    private var found: [ProviderID] {
        shown.filter { id in status(id).map { if case .notInstalled = $0.state { false } else { true } } ?? false }
            .sorted { (status($0)?.state.isReady == true ? 0 : 1) < (status($1)?.state.isReady == true ? 0 : 1) }
    }

    private var others: [ProviderID] { shown.filter { !found.contains($0) } }

    /// Google shut off Gemini CLI for personal accounts; once Antigravity works it is the Gemini route, so the dead row goes.
    private var shown: [ProviderID] {
        let geminiCLIIsDead = if case .unavailable = status(.geminiCLI)?.state { true } else { false }
        guard geminiCLIIsDead, status(.antigravity)?.state.isReady == true else { return order }
        return order.filter { $0 != .geminiCLI }
    }

    private func status(_ id: ProviderID) -> ProviderStatus? { app.statuses.first { $0.id == id } }

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 14) {
                PageHeader(title: "AI cleanup",
                           subtitle: "Utter tidies up what you say with AI you already pay for. It finds the tools signed in on this Mac, so there's nothing new to subscribe to.")
                current
            }
            if app.statuses.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Looking for Claude Code, Codex and others on this Mac…").font(Typeface.control).foregroundStyle(Palette.inkSoft)
                }
                .transition(.opacity)
            } else if !found.isEmpty {
                group("Found on this Mac", found).transition(.opacity)
            }
            if !app.statuses.isEmpty, !others.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        withAnimation(Motion.reveal) { showingMore.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .rotationEffect(.degrees(showingMore ? 90 : 0))
                            Text("More ways to clean up").font(.system(size: 13, weight: .semibold))
                            Text("API keys and local models").font(Typeface.meta).foregroundStyle(Palette.inkSoft)
                        }
                        .foregroundStyle(Palette.ink)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if showingMore {
                        group(nil, others)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            }
            Text("Speech is turned into text on this Mac by Apple's speech model. Only the text goes to the AI you pick, and only to clean it up.")
                .font(Typeface.meta).foregroundStyle(Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
        }
        .task { if app.statuses.isEmpty { await app.detectProviders() } }
        .animation(Motion.reveal, value: app.statuses.isEmpty)
    }

    @ViewBuilder private var current: some View {
        HStack(spacing: 12) {
            if let active = app.activeProvider {
                ProviderMark(id: active, size: 22)
                Text(app.settings.provider == "auto" ? "Using \(active.displayName), the first one ready" : "Using \(active.displayName)")
                    .font(Typeface.controlStrong).foregroundStyle(Palette.ink)
            } else {
                Text("No AI found yet, so Utter uses its basic cleanup").font(Typeface.controlStrong).foregroundStyle(Palette.ink)
            }
            Spacer()
            if app.settings.provider != "auto" {
                Button("Choose automatically") { app.update { $0.provider = "auto" } }.buttonStyle(InkButtonStyle())
            }
            Button(app.detecting ? "Looking…" : "Look again") { Task { await app.detectProviders() } }
                .buttonStyle(InkButtonStyle())
                .disabled(app.detecting)
        }
    }

    private func group(_ title: String?, _ ids: [ProviderID]) -> some View {
        SettingGroup(title: title) {
            ForEach(ids, id: \.self) { id in
                ProviderRow(id: id, status: status(id), testing: testing == id, result: results[id]) {
                    test(id)
                }
            }
        }
    }

    private func test(_ id: ProviderID) {
        testing = id
        results[id] = nil
        Task {
            var settings = app.settings
            settings.provider = id.rawValue
            let sample = "um so I was thinking we should meet at two, actually no, let's do three on thursday"
            let result = await DictationPipeline().clean(sample, context: DictationContext(appName: "Slack", bundleID: "com.tinyspeck.slackmacgap"),
                                                         settings: settings, provider: id)
            results[id] = result.provider == id.displayName
                ? "\u{201C}\(result.text)\u{201D} in \(String(format: "%.1f", Double(result.milliseconds) / 1000)) s"
                : "Didn't answer: \(result.notes.first ?? "no reply")"
            testing = nil
            await app.detectProviders()
        }
    }
}

private struct ProviderRow: View {
    let id: ProviderID
    let status: ProviderStatus?
    let testing: Bool
    let result: String?
    let onTest: () -> Void

    @State private var app = AppModel.shared
    @State private var editingKey = false
    @State private var key = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ProviderMark(id: id, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(id.displayName).font(Typeface.controlStrong).foregroundStyle(Palette.ink)
                        if let status { stateLabel(status.state) }
                    }
                    Text(LocalizedStringKey(detail)).font(Typeface.meta).foregroundStyle(Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                actions
            }
            if editingKey {
                HStack(spacing: 8) {
                    PaperField(placeholder: "Paste your \(id.displayName) key", text: $key, secure: true)
                    Button("Save") {
                        if let name = id.apiKeyName { KeyStore.set(name, key.trimmed.nilIfEmpty) }
                        key = ""
                        editingKey = false
                        Task { await app.detectProviders() }
                    }
                    .buttonStyle(InkButtonStyle(prominent: true))
                    .disabled(key.trimmed.isEmpty)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
                Text("Saved in your Mac's keychain. It only leaves this Mac to call \(id.displayName).")
                    .font(Typeface.meta).foregroundStyle(Palette.inkSoft)
            }
            if let result {
                Text(result).font(Typeface.serif(13.5, italic: true)).foregroundStyle(Palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 12)
        .animation(Motion.reveal, value: editingKey)
        .animation(Motion.reveal, value: result)
    }

    private var ready: Bool { status?.state.isReady == true }

    private var detail: String {
        guard let status else { return "Checking…" }
        switch status.state {
        case .ready(let d):
            guard let model = status.model, !d.localizedCaseInsensitiveContains(model) else { return d }
            return "\(d), using \(model)"
        case .needsSignIn(let hint): return hint
        case .unavailable(let reason): return reason
        case .notInstalled: return id.setupHint
        }
    }

    private func stateLabel(_ state: ProviderState) -> some View {
        let (dot, text): (Color, Color) = switch state {
        case .ready: (Palette.ready, Palette.ready)
        case .needsSignIn: (Palette.caution, Palette.caution)
        default: (Palette.inkFaint, Palette.inkSoft)
        }
        return HStack(spacing: 4) {
            Circle().fill(dot).frame(width: 6, height: 6)
            Text(state.label).font(Typeface.meta).foregroundStyle(text)
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            if ready {
                Button(testing ? "Testing…" : "Test", action: onTest).buttonStyle(InkButtonStyle()).disabled(testing)
                if app.activeProvider == id {
                    Label("In use", systemImage: "checkmark")
                        .font(Typeface.controlStrong)
                        .foregroundStyle(Palette.ready)
                        .frame(height: 30)
                        .padding(.horizontal, 6)
                } else {
                    Button("Use") { app.update { $0.provider = id.rawValue } }
                        .buttonStyle(InkButtonStyle(prominent: true))
                }
            }
            if case .needsSignIn = status?.state, id.signInArguments != nil {
                Button(app.signingIn == id ? "Waiting for sign-in…" : "Sign in") { app.signIn(id) }
                    .buttonStyle(InkButtonStyle(prominent: app.activeProvider == nil))
            }
            if id.apiKeyName != nil {
                Button(ready ? "Change key" : "Add key") { editingKey.toggle() }.buttonStyle(InkButtonStyle())
            }
        }
    }
}
