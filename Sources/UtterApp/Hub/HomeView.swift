import SwiftUI
import UtterCore

struct HomeView: View {
    @State private var app = AppModel.shared
    @State private var query = ""

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 10) {
                Text(greeting).font(Typeface.title).foregroundStyle(Palette.ink)
                summary
            }
            if app.history.isEmpty {
                EmptyHistory(trigger: app.settings.trigger)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("What you've said").font(Typeface.heading).foregroundStyle(Palette.ink)
                        Spacer()
                        SearchField(text: $query)
                    }
                    StenoPage(entries: filtered)
                }
            }
        }
    }

    private var filtered: [HistoryEntry] {
        let q = query.trimmed.lowercased()
        let list = q.isEmpty ? app.history : app.history.filter {
            $0.finalText.lowercased().contains(q) || $0.rawText.lowercased().contains(q) || ($0.appName ?? "").lowercased().contains(q)
        }
        return Array(list.prefix(300))
    }

    /// Snapshots use a sample name, so pictures of the app never carry the owner's.
    static var nameOverride: String?

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let part = hour < 5 ? "Working late" : hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening"
        let first = Self.nameOverride ?? NSFullUserName().split(separator: " ").first.map { $0.trimmingCharacters(in: .letters.inverted) } ?? ""
        return first.isEmpty ? part : "\(part), \(first)"
    }

    @ViewBuilder private var summary: some View {
        let stats = app.stats
        if stats.totalWords > 0 {
            Text(summaryText(stats))
                .font(Typeface.prose)
                .lineSpacing(5)
                .foregroundStyle(Palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 560, alignment: .leading)
        }
    }

    private func summaryText(_ s: UsageStats) -> String {
        let n = NumberFormatter.localizedString(from: NSNumber(value: s.wordsThisWeek), number: .decimal)
        var parts: [String] = []
        if s.wordsThisWeek > 0 {
            parts.append("This week you said \(n) words at \(s.averageWPM) words a minute, which saved you about \(duration(s.minutesSaved)) of typing.")
        } else {
            let total = NumberFormatter.localizedString(from: NSNumber(value: s.totalWords), number: .decimal)
            parts.append("You've dictated \(total) words so far.")
        }
        if s.currentStreak > 1 { parts.append("You're on a \(s.currentStreak)-day streak.") }
        return parts.joined(separator: " ")
    }

    private func duration(_ minutes: Int) -> String {
        if minutes < 60 { return "\(max(minutes, 1)) minute\(minutes == 1 ? "" : "s")" }
        let hours = Double(minutes) / 60
        return hours < 10 ? String(format: "%.1f hours", hours) : "\(Int(hours)) hours"
    }
}

private struct EmptyHistory: View {
    let trigger: DictationKey

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("Hold").font(Typeface.prose)
                KeyCaps(key: trigger)
                Text("in any app and talk. Let go, and your words appear at the cursor.").font(Typeface.prose)
            }
            .foregroundStyle(Palette.ink)
            Text("Say \u{201C}um\u{201D}, change your mind mid-sentence, list things out. Utter tidies it up the way you'd have typed it. Everything you dictate shows up here.")
                .font(Typeface.proseSmall)
                .lineSpacing(4)
                .foregroundStyle(Palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
    }
}

private struct SearchField: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Palette.inkFaint)
            TextField("Search", text: $text, prompt: Text("Search").foregroundStyle(Palette.inkSoft))
                .textFieldStyle(.plain).font(Typeface.control)
                .focused($focused)
                .onExitCommand { text = ""; focused = false }
        }
        .background { Button("") { focused = true }.keyboardShortcut("f", modifiers: .command).hidden() }
        .padding(.horizontal, 9)
        .frame(width: 190, height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.paperRaised))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(focused ? Palette.inkSoft : Palette.inkFaint.opacity(0.85)))
    }
}

/// History laid out like a steno pad: the time sits in the margin, left of the red rule.
struct StenoPage: View {
    let entries: [HistoryEntry]
    static let margin: CGFloat = 72

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(groups, id: \.title) { group in
                Text(group.title)
                    .font(Typeface.serif(13, weight: .bold))
                    .foregroundStyle(Palette.inkSoft)
                    .padding(.leading, Self.margin + 18)
                    .padding(.top, 18)
                    .padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(alignment: .leading) { MarginRule() }
                ForEach(group.entries) { entry in
                    HistoryRow(entry: entry)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.paperRaised))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.rule))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var groups: [(title: String, entries: [HistoryEntry])] {
        let calendar = Calendar.current
        var out: [(String, [HistoryEntry])] = []
        for entry in entries {
            let title: String
            if calendar.isDateInToday(entry.date) { title = "Today" }
            else if calendar.isDateInYesterday(entry.date) { title = "Yesterday" }
            else { title = entry.date.formatted(.dateTime.weekday(.wide).month(.wide).day()) }
            if out.last?.0 == title { out[out.count - 1].1.append(entry) } else { out.append((title, [entry])) }
        }
        return out
    }
}

private struct MarginRule: View {
    var body: some View {
        Rectangle().fill(Palette.margin.opacity(0.55)).frame(width: 1).padding(.leading, StenoPage.margin)
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry
    @State private var hovering = false
    @State private var showOriginal = false
    @State private var copied = false
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(entry.date.formatted(date: .omitted, time: .shortened))
                .font(Typeface.meta)
                .monospacedDigit()
                .foregroundStyle(Palette.inkSoft)
                .frame(width: StenoPage.margin - 12, alignment: .trailing)
                .padding(.trailing, 12)
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.finalText)
                    .font(Typeface.serif(15.5))
                    .lineSpacing(4)
                    .foregroundStyle(Palette.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if showOriginal {
                    Text(entry.rawText)
                        .font(Typeface.serif(14, italic: true))
                        .lineSpacing(3)
                        .foregroundStyle(Palette.inkSoft)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                HStack(spacing: 14) {
                    Text(caption).font(Typeface.meta).foregroundStyle(Palette.inkSoft)
                    Spacer()
                    if hovering {
                        HStack(spacing: 12) {
                            if entry.rawText != entry.finalText {
                                RowAction(title: showOriginal ? "Hide what you said" : "What you said") {
                                    withAnimation(Motion.reveal) { showOriginal.toggle() }
                                }
                            }
                            RowAction(title: copied ? "Copied" : "Copy") {
                                TextInserter.copy(entry.finalText)
                                copied = true
                            }
                            RowAction(title: "Delete") { AppModel.shared.deleteHistory(entry, undoManager: undoManager) }
                        }
                        .transition(.opacity)
                    }
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, 18)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .leading) { MarginRule() }
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.rule.opacity(0.7)).frame(height: 1).padding(.leading, StenoPage.margin + 1) }
        .contentShape(Rectangle())
        .onHover { h in withAnimation(Motion.quick) { hovering = h } }
    }

    private var caption: String {
        var bits: [String] = []
        if entry.mode == .command { bits.append("Command") }
        if let app = entry.appName { bits.append(app) }
        bits.append(entry.provider == "Rules" ? "basic cleanup" : "cleaned by \(entry.provider)")
        return bits.joined(separator: ", ")
    }
}

private struct RowAction: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.inkSoft)
        }
        .buttonStyle(.plain)
    }
}
