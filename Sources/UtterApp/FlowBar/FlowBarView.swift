import SwiftUI
import UtterCore

struct FlowBarView: View {
    var onHitRect: (CGRect) -> Void

    @State private var bar = BarModel.shared
    @State private var app = AppModel.shared
    @State private var capsuleRect: CGRect = .zero
    @State private var noticeRect: CGRect = .zero

    var body: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 0)
            if let notice = bar.notice {
                NoticeCard(notice: notice)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { noticeRect = $0; report() }
                    .transition(Motion.reduce ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)).combined(with: .offset(y: 10)))
                    .id(notice.id)
            }
            capsule
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { capsuleRect = $0; report() }
        }
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(Motion.reveal, value: bar.notice)
        .animation(Motion.reveal, value: bar.phase)
        .animation(Motion.reveal, value: bar.hovering)
        .onChange(of: bar.notice == nil) { _, gone in if gone { noticeRect = .zero; report() } }
    }

    private func report() {
        onHitRect(noticeRect == .zero ? capsuleRect : capsuleRect.union(noticeRect))
    }

    @ViewBuilder private var capsule: some View {
        Group {
            switch bar.phase {
            case .idle:
                IdleCapsule(expanded: bar.hovering, trigger: app.settings.trigger)
                    .onTapGesture { DictationController.shared.start(handsFree: true) }
            case .listening(let handsFree, let command):
                ListeningCapsule(handsFree: handsFree, command: command, levels: bar.levels)
            case .processing(let command):
                ProcessingCapsule(command: command)
            }
        }
        .contextMenu {
            Button("Paste last dictation") { DictationController.shared.pasteLast() }.disabled(app.lastEntry == nil)
            Button("Hide for 1 hour") {
                bar.hidden = true
                bar.hiddenUntil = Date().addingTimeInterval(3600)
            }
            Divider()
            Button("Open Utter") { HubWindowController.shared?.show(page: nil) }
        }
    }
}

private struct CapsuleBackground: View {
    var body: some View {
        Capsule(style: .continuous)
            .fill(Palette.barFill)
            .overlay(Capsule(style: .continuous).strokeBorder(Palette.barInk.opacity(0.14)))
            .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
    }
}

private struct IdleCapsule: View {
    let expanded: Bool
    let trigger: TriggerKey

    var body: some View {
        ZStack {
            if expanded {
                HStack(spacing: 6) {
                    Text("Hold").foregroundStyle(Palette.barInk.opacity(0.7))
                    Text(trigger.capLabel)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(Palette.barInk)
                        .padding(.horizontal, 5).frame(height: 17)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Palette.barInk.opacity(0.14)))
                    Text("to dictate, or click to start").foregroundStyle(Palette.barInk.opacity(0.7))
                }
                .font(.system(size: 12))
                .fixedSize()
                .transition(.opacity)
            }
        }
        .padding(.horizontal, expanded ? 14 : 0)
        .frame(width: expanded ? nil : 44, height: expanded ? 30 : 9)
        .background(CapsuleBackground().opacity(expanded ? 1 : 0.72))
        .contentShape(Capsule())
    }
}

private struct ListeningCapsule: View {
    let handsFree: Bool
    let command: Bool
    let levels: [Float]

    var body: some View {
        HStack(spacing: 10) {
            if handsFree {
                CircleButton(symbol: "xmark", label: "Cancel") { DictationController.shared.cancel(undoable: true) }
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
            } else {
                Circle().fill(Palette.margin).frame(width: 7, height: 7).padding(.leading, 4)
            }
            if command {
                Text("Command").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.barInk.opacity(0.85))
            }
            LevelBars(levels: levels)
            if handsFree {
                CircleButton(symbol: "stop.fill", label: "Stop and type it", filled: true) { DictationController.shared.stop() }
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .padding(.horizontal, handsFree ? 5 : 12)
        .frame(height: 34)
        .background(CapsuleBackground())
    }
}

private struct LevelBars: View {
    let levels: [Float]

    var body: some View {
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                Capsule(style: .continuous)
                    .fill(Palette.barInk)
                    .frame(width: 3, height: 3 + CGFloat(min(max(level, 0), 1)) * 18)
            }
        }
        .frame(height: 22)
        .animation(.easeOut(duration: 0.09), value: levels)
        .accessibilityLabel("Listening")
    }
}

private struct ProcessingCapsule: View {
    let command: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: Motion.reduce)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<14, id: \.self) { i in
                    let phase = sin(t * 5 - Double(i) * 0.45)
                    Capsule(style: .continuous)
                        .fill(Palette.barInk.opacity(Motion.reduce ? 0.6 : 0.35 + 0.5 * max(0, phase)))
                        .frame(width: 3, height: Motion.reduce ? 6 : 4 + 6 * CGFloat(max(0, phase)))
                }
            }
        }
        .frame(height: 22)
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(CapsuleBackground())
        .accessibilityLabel(command ? "Working on your command" : "Cleaning up your dictation")
    }
}

private struct CircleButton: View {
    let symbol: String
    let label: String
    var filled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: filled ? 9 : 10, weight: .bold))
                .foregroundStyle(filled ? Palette.barFill : Palette.barInk)
                .frame(width: 24, height: 24)
                .background(Circle().fill(filled ? Palette.barInk : Palette.barInk.opacity(0.14)))
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct NoticeCard: View {
    let notice: BarModel.Notice
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content
        }
        .padding(14)
        .frame(width: isWide ? 340 : nil, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Palette.barFill)
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.barInk.opacity(0.12)))
                .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
        )
        .foregroundStyle(Palette.barInk)
    }

    private var isWide: Bool {
        switch notice.kind {
        case .noTextField, .answer: true
        default: false
        }
    }

    @ViewBuilder private var content: some View {
        switch notice.kind {
        case .cancelled:
            HStack(spacing: 18) {
                Text("Dictation cancelled").font(Typeface.control)
                CardButton(title: "Undo", prominent: true) { DictationController.shared.undoCancel() }
            }
        case .noTextField(let text):
            quote(text, lines: 4)
            Text("No text box was selected, so nothing was typed.").font(Typeface.meta).foregroundStyle(Palette.barInk.opacity(0.65))
            HStack {
                Spacer()
                CardButton(title: copied ? "Copied" : "Copy", prominent: true) {
                    TextInserter.copy(text)
                    copied = true
                }
            }
        case .answer(let text):
            if text.count > 360 {
                ScrollView { quote(text, lines: nil).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(height: 200)
            } else {
                quote(text, lines: nil)
            }
            HStack {
                Spacer()
                CardButton(title: "Close") { BarModel.shared.dismissNotice() }
                CardButton(title: copied ? "Copied" : "Copy", prominent: true) {
                    TextInserter.copy(text)
                    copied = true
                }
            }
        case .learned(let words):
            HStack(spacing: 12) {
                short("Added \(words.map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ")) to your dictionary")
                CardButton(title: "Undo") {
                    AppModel.shared.forgetLearned(words)
                    BarModel.shared.dismissNotice()
                }
            }
        case .message(let text):
            short(text)
        case .error(let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Color(hex: 0xD9A441))
                    .accessibilityLabel("Problem")
                short(text)
            }
        }
    }

    private func short(_ text: String) -> some View {
        Text(text).font(Typeface.control).frame(maxWidth: 300, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }

    private func quote(_ text: String, lines: Int?) -> some View {
        Text(text)
            .font(Typeface.serif(14.5))
            .lineSpacing(3)
            .lineLimit(lines)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct CardButton: View {
    let title: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(prominent ? Palette.barFill : Palette.barInk)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(Capsule(style: .continuous).fill(prominent ? Palette.barInk : Palette.barInk.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }
}
