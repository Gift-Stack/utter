import SwiftUI
import UtterCore

struct DictionaryView: View {
    @State private var app = AppModel.shared
    @State private var word = ""
    @State private var heardAs = ""
    @FocusState private var focused: Bool

    var body: some View {
        PageScroll {
            PageHeader(title: "Dictionary",
                       subtitle: "Names, brands and jargon Utter should always spell your way. When you fix a word right after dictating, Utter adds it here for you.")
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    PaperField(placeholder: "Word or name, like Tunde", text: $word).focused($focused)
                    PaperField(placeholder: "Heard as (optional)", text: $heardAs).frame(width: 190)
                    Button("Add", action: add).buttonStyle(InkButtonStyle(prominent: true)).disabled(word.trimmed.isEmpty)
                        .keyboardShortcut(.return, modifiers: [])
                }
                Text("Fill in \u{201C}heard as\u{201D} when speech recognition keeps writing something else, for example Toon Day for Tunde.")
                    .font(Typeface.meta).foregroundStyle(Palette.inkSoft)
            }
            if app.dictionary.isEmpty {
                Text("Your dictionary is empty. Add the names you say most.")
                    .font(Typeface.proseSmall).foregroundStyle(Palette.inkSoft)
            } else {
                SettingGroup {
                    ForEach(app.dictionary) { entry in DictionaryRow(entry: entry) }
                }
            }
        }
    }

    private func add() {
        let correct = word.trimmed, heard = heardAs.trimmed
        guard !correct.isEmpty else { return }
        if heard.isEmpty { app.addWord(correct) } else { app.addWord(heard, replacement: correct) }
        word = ""
        heardAs = ""
        focused = true
    }
}

private struct DictionaryRow: View {
    let entry: DictionaryEntry
    @State private var hovering = false
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.replacement ?? entry.phrase).font(Typeface.serif(15.5)).foregroundStyle(Palette.ink)
                if entry.replacement != nil {
                    Text("Replaces \u{201C}\(entry.phrase)\u{201D}").font(Typeface.meta).foregroundStyle(Palette.inkSoft)
                }
            }
            Spacer()
            if entry.source == .learned {
                Text("Learned from your edits").font(Typeface.meta).foregroundStyle(Palette.inkSoft)
            }
            Button { AppModel.shared.removeWord(entry, undoManager: undoManager) } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.inkSoft).frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0)
            .help("Remove \(entry.replacement ?? entry.phrase)")
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onHover { h in withAnimation(Motion.quick) { hovering = h } }
    }
}

struct SnippetsView: View {
    @State private var app = AppModel.shared
    @State private var trigger = ""
    @State private var expansion = ""

    var body: some View {
        PageScroll {
            PageHeader(title: "Snippets",
                       subtitle: "Say a short cue and Utter types the whole thing: your address, a calendar link, a sign-off.")
            VStack(alignment: .leading, spacing: 10) {
                PaperField(placeholder: "When I say, for example \u{201C}my calendar link\u{201D}", text: $trigger)
                PaperEditor(placeholder: "Type this instead", text: $expansion)
                HStack {
                    Spacer()
                    Button("Save snippet", action: save).buttonStyle(InkButtonStyle(prominent: true))
                        .disabled(trigger.trimmed.isEmpty || expansion.trimmed.isEmpty)
                }
            }
            if !app.snippets.isEmpty {
                SettingGroup {
                    ForEach(app.snippets) { snippet in SnippetRow(snippet: snippet) }
                }
            }
        }
    }

    private func save() {
        app.saveSnippet(Snippet(trigger: trigger.trimmed, expansion: expansion.trimmingCharacters(in: .whitespacesAndNewlines)))
        trigger = ""
        expansion = ""
    }
}

private struct SnippetRow: View {
    let snippet: Snippet
    @State private var hovering = false
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\u{201C}\(snippet.trigger)\u{201D}").font(Typeface.serif(15, weight: .bold)).foregroundStyle(Palette.ink)
                Text(snippet.expansion).font(Typeface.serif(14)).foregroundStyle(Palette.inkSoft).lineLimit(3)
            }
            Spacer()
            Button { AppModel.shared.removeSnippet(snippet, undoManager: undoManager) } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.inkSoft).frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0)
            .help("Delete this snippet")
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onHover { h in withAnimation(Motion.quick) { hovering = h } }
    }
}

struct StyleView: View {
    @State private var app = AppModel.shared

    var body: some View {
        PageScroll {
            PageHeader(title: "Style", subtitle: "How your words should read, depending on where you're writing.")
            VStack(alignment: .leading, spacing: 10) {
                Text("How much to edit").font(Typeface.serif(15, weight: .bold)).foregroundStyle(Palette.ink)
                Picker("How much to edit", selection: Binding(get: { app.settings.cleanup }, set: { v in app.update { $0.cleanup = v } })) {
                    ForEach(CleanupLevel.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Text(app.settings.cleanup.summary).font(Typeface.meta).foregroundStyle(Palette.inkSoft)
            }
            ForEach(AppCategory.allCases) { category in
                ToneSection(category: category)
            }
        }
    }
}

private struct ToneSection: View {
    let category: AppCategory
    @State private var app = AppModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(category.title).font(Typeface.serif(15, weight: .bold)).foregroundStyle(Palette.ink)
                Text(category.examples).font(Typeface.meta).foregroundStyle(Palette.inkSoft)
            }
            HStack(alignment: .top, spacing: 10) {
                ForEach(category.tones) { tone in
                    let selected = app.settings.tone(for: category) == tone
                    Button { app.update { $0.styles[category] = tone } } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(tone.title).font(Typeface.serif(16, weight: .bold)).foregroundStyle(Palette.ink)
                            Text(tone.sample).font(Typeface.serif(13)).lineSpacing(2).foregroundStyle(Palette.inkSoft)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Text(tone.summary).font(Typeface.meta).foregroundStyle(Palette.inkSoft)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? Palette.paperRaised : .clear))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(selected ? Palette.ink : Palette.rule, lineWidth: selected ? 1.5 : 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .animation(Motion.quick, value: selected)
                }
            }
        }
    }
}

struct PaperField: View {
    let placeholder: String
    @Binding var text: String
    var secure = false

    var body: some View {
        ZStack(alignment: .leading) {
            if text.isEmpty {
                Text(placeholder).foregroundStyle(Palette.inkSoft).allowsHitTesting(false).accessibilityHidden(true)
            }
            Group {
                if secure { SecureField("", text: $text) } else { TextField("", text: $text) }
            }
            .textFieldStyle(.plain)
            .foregroundStyle(Palette.ink)
            .accessibilityLabel(placeholder)
        }
        .font(.system(size: 13.5))
        .padding(.horizontal, 11)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.paperRaised))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.inkFaint.opacity(0.85)))
    }
}

struct PaperEditor: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .scrollContentBackground(.hidden)
                .font(Typeface.serif(15))
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
            if text.isEmpty {
                Text(placeholder).font(Typeface.serif(15)).foregroundStyle(Palette.inkSoft)
                    .padding(.horizontal, 11).padding(.vertical, 8).allowsHitTesting(false)
            }
        }
        .frame(minHeight: 90)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.paperRaised))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.rule))
    }
}
