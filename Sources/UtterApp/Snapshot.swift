import AppKit
import SwiftUI
import UtterCore

/// `Utter --snapshot <folder>` renders every hub page and bar state to PNG files, in light and
/// dark. Point UTTER_HOME at an empty folder first: it fills that folder with sample data.
@MainActor
enum Snapshot {
    static func run(to folder: URL) async {
        guard ProcessInfo.processInfo.environment["UTTER_HOME"] != nil else {
            FileHandle.standardError.write(Data("Set UTTER_HOME to an empty folder so sample data does not touch your own.\n".utf8))
            exit(2)
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if ProcessInfo.processInfo.environment["UTTER_SNAPSHOT_EMPTY"] == nil { seed() }
        HomeView.nameOverride = "Sam"
        let model = AppModel.shared
        model.reload()
        await model.detectProviders()
        await model.checkSpeech()
        model.hotkeyActive = true

        let navigation = HubNavigation()
        let pages: [HubPage] = [.welcome, .home, .dictionary, .snippets, .style, .ai, .settings]
        for dark in [false, true] {
            for page in pages {
                navigation.page = page
                let view = HubView(navigation: navigation)
                await save(view, size: NSSize(width: 1000, height: 720), dark: dark, to: folder.appendingPathComponent("hub-\(page.rawValue)\(dark ? "-dark" : "").png"))
            }
        }

        if let word = model.dictionary.first {
            navigation.page = .dictionary
            model.removeWord(word)
            for dark in [false, true] {
                await save(HubView(navigation: navigation), size: NSSize(width: 1000, height: 720), dark: dark,
                           to: folder.appendingPathComponent("hub-undo\(dark ? "-dark" : "").png"))
            }
            if let notice = model.undoNotice { model.undo(notice.id) }
            let restored = model.dictionary.contains { $0.id == word.id } && Store.shared.loadDictionary().contains { $0.id == word.id }
            FileHandle.standardError.write(Data("undo restored \(word.phrase): \(restored)\n".utf8))
        }

        model.update {
            $0.otherLanguages = ["es_ES", "fr_FR"]
            $0.whisperMode = true
        }
        await model.checkOtherLanguages()
        navigation.page = .settings
        for dark in [false, true] {
            await save(HubView(navigation: navigation), size: NSSize(width: 1000, height: 2200), dark: dark,
                       to: folder.appendingPathComponent("hub-settings-full\(dark ? "-dark" : "").png"))
        }

        model.permissionsOverride = true
        model.refreshPermissions()
        navigation.page = .home
        for dark in [false, true] {
            let framed = HubView(navigation: navigation)
                .frame(width: 1000, height: 660)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.black.opacity(dark ? 0.55 : 0.12)))
                .shadow(color: .black.opacity(dark ? 0.45 : 0.16), radius: 22, y: 10)
                .padding(40)
            await save(framed, size: NSSize(width: 1080, height: 740), dark: dark, transparent: true,
                       to: folder.appendingPathComponent("readme-home\(dark ? "-dark" : "").png"))
        }
        model.permissionsOverride = nil
        model.refreshPermissions()

        for dark in [false, true] {
            let pickers = [
                KeyListener(),
                KeyListener(showing: nil, problem: nil),
                KeyListener(showing: DictationKey(modifiers: [.leftControl, .leftOption]), problem: nil),
                KeyListener(showing: nil, problem: DictationKey(modifiers: [], keyCode: 0, keyName: "A").problem),
            ]
            let sheet = VStack(alignment: .leading, spacing: 30) {
                ForEach(pickers.indices, id: \.self) { KeyRecorder(listener: pickers[$0]) }
            }
            .padding(36)
            .frame(width: 680, height: 470, alignment: .topLeading)
            .background(Palette.paper)
            await save(sheet, size: NSSize(width: 680, height: 470), dark: dark,
                       to: folder.appendingPathComponent("key-picker\(dark ? "-dark" : "").png"))
        }

        let bar = BarModel.shared
        let states: [(String, () -> Void)] = [
            ("idle", { bar.phase = .idle; bar.notice = nil; bar.hovering = false }),
            ("idle-hover", { bar.hovering = true }),
            ("listening", { bar.hovering = false; bar.phase = .listening(handsFree: false, command: false); bar.levels = wave() }),
            ("handsfree", { bar.phase = .listening(handsFree: true, command: false); bar.levels = wave() }),
            ("command", { bar.phase = .listening(handsFree: false, command: true); bar.levels = wave() }),
            ("processing", { bar.phase = .processing(command: false) }),
            ("cancelled", { bar.phase = .idle; bar.notice = .init(kind: .cancelled, lifetime: 60) }),
            ("no-textbox", { bar.notice = .init(kind: .noTextField("Can you send the deck to Tunde before Thursday? I'd like his notes on the pricing slide."), lifetime: 60) }),
            ("answer", { bar.notice = .init(kind: .answer("Standup moved to 10:30 on Thursdays starting next week. Tunde owns the agenda, and the notes go in the team channel."), lifetime: 60) }),
            ("learned", { bar.notice = .init(kind: .learned(["Tunde"]), lifetime: 60) }),
            ("error", { bar.notice = .init(kind: .error("Couldn't reach Codex in time, so the basic cleanup was used."), lifetime: 60) }),
        ]
        for (name, apply) in states {
            apply()
            await save(FlowBarView { _ in }.background(Color(hex: 0x8A9199)), size: FlowBarController.size, dark: false,
                       to: folder.appendingPathComponent("bar-\(name).png"))
        }
        print("Saved snapshots to \(folder.path)")
        exit(0)
    }

    private static func wave() -> [Float] { [0.1, 0.25, 0.5, 0.8, 0.6, 0.9, 0.7, 0.4, 0.65, 0.85, 0.5, 0.3, 0.2, 0.1] }

    private static func save<V: View>(_ view: V, size: NSSize, dark: Bool, transparent: Bool = false, to url: URL) async {
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if transparent {
            window.isOpaque = false
            window.backgroundColor = .clear
        }
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.orderFrontRegardless()
        for _ in 0..<12 {
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        window.orderOut(nil)
    }

    private static func seed() {
        let store = Store.shared
        guard store.loadHistory(limit: 1).isEmpty else { return }
        let now = Date()
        let samples: [(String, String, String, String, TimeInterval)] = [
            ("um so can you send the deck to toon day before thursday, I'd like his notes on the pricing slide",
             "Can you send the deck to Tunde before Thursday? I'd like his notes on the pricing slide.", "Slack", "com.tinyspeck.slackmacgap", 12 * 60),
            ("hey are you free for lunch tomorrow, let's do twelve, actually no, twelve thirty",
             "hey are you free for lunch tomorrow? let's do 12:30", "Messages", "com.apple.MobileSMS", 95 * 60),
            ("write a function that takes the history entries and groups them by day uh newest first and returns the title for each group",
             "Write a function that takes the history entries and groups them by day, newest first, and returns the title for each group.", "Cursor", "com.todesktop.230313mzl4w4u92", 3 * 3600),
            ("hi Ada thanks for the quick turnaround, the numbers look right to me, two small things, the date on page three should be the fourteenth and the total is missing the shipping line",
             "Hi Ada,\n\nThanks for the quick turnaround. The numbers look right to me. Two small things:\n\n1. The date on page 3 should be the 14th.\n2. The total is missing the shipping line.",
             "Mail", "com.apple.mail", 26 * 3600),
            ("note to self, call the landlord about the boiler and pick up the dry cleaning",
             "Note to self: call the landlord about the boiler and pick up the dry cleaning.", "Notes", "com.apple.Notes", 28 * 3600),
            ("can we push the launch review to friday, the onboarding copy isn't ready",
             "Can we push the launch review to Friday? The onboarding copy isn't ready.", "Linear", "com.linear", 50 * 3600),
        ]
        let cleanedBy = ["Claude Code", "Codex", "Claude Code", "Antigravity (Gemini)", "Claude Code", "Codex"]
        for (index, (raw, final, app, bundle, ago)) in samples.enumerated().reversed() {
            store.appendHistory(HistoryEntry(date: now.addingTimeInterval(-ago), rawText: raw, finalText: final, appName: app, bundleID: bundle,
                                             category: AppClassifier.category(bundleID: bundle, appName: app, windowTitle: nil, url: nil),
                                             provider: cleanedBy[index], durationSeconds: Double(final.wordCount) / 2.4, processingMs: 1700))
        }
        _ = store.addDictionaryEntry(DictionaryEntry(phrase: "toon day", replacement: "Tunde"))
        _ = store.addDictionaryEntry(DictionaryEntry(phrase: "Vantly"))
        _ = store.addDictionaryEntry(DictionaryEntry(phrase: "Ada Okafor", source: .learned))
        _ = store.addDictionaryEntry(DictionaryEntry(phrase: "Kubernetes"))
        store.saveSnippets([
            Snippet(trigger: "my calendar link", expansion: "https://cal.com/you/30min"),
            Snippet(trigger: "my address", expansion: "221 Maple Street, Springfield"),
        ])
    }
}
