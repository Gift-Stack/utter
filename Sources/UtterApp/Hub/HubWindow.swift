import AppKit
import SwiftUI
import UtterCore

enum HubPage: String, CaseIterable, Identifiable {
    case welcome, home, dictionary, snippets, style, ai, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .welcome: "Set up"
        case .home: "Home"
        case .dictionary: "Dictionary"
        case .snippets: "Snippets"
        case .style: "Style"
        case .ai: "AI cleanup"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .welcome: "checklist"
        case .home: "text.alignleft"
        case .dictionary: "character.book.closed"
        case .snippets: "text.badge.plus"
        case .style: "textformat"
        case .ai: "cpu"
        case .settings: "gearshape"
        }
    }

    static let sidebar: [HubPage] = [.home, .dictionary, .snippets, .style, .ai, .settings]
}

@MainActor
@Observable
final class HubNavigation {
    var page: HubPage = .home
}

@MainActor
final class HubWindowController: NSObject, NSWindowDelegate {
    static weak var shared: HubWindowController?

    private var window: NSWindow?
    let navigation = HubNavigation()

    override init() {
        super.init()
        Self.shared = self
    }

    func show(page: HubPage?) {
        if let page { navigation.page = page }
        if window == nil { makeWindow() }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func makeWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 660),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Utter"
        window.minSize = NSSize(width: 820, height: 560)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.backgroundColor = NSColor(Palette.paper)
        window.contentView = NSHostingView(rootView: HubView(navigation: navigation))
        window.center()
        window.setFrameAutosaveName("UtterHub")
        self.window = window
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

struct HubView: View {
    @Bindable var navigation: HubNavigation
    @State private var app = AppModel.shared

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(navigation: navigation)
            Rectangle().fill(Palette.rule).frame(width: 1)
            ZStack(alignment: .bottom) {
                Palette.paper
                page
                    .id(navigation.page)
                    .transition(.opacity)
                if let notice = app.undoNotice {
                    UndoToast(notice: notice)
                        .padding(.bottom, 22)
                        .transition(Motion.reduce ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        .id(notice.id)
                }
            }
            .animation(Motion.quick, value: navigation.page)
            .animation(Motion.reveal, value: app.undoNotice)
        }
        .ignoresSafeArea()
        .frame(minWidth: 820, minHeight: 560)
        .onAppear { app.refreshPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in app.refreshPermissions() }
    }

    @ViewBuilder private var page: some View {
        switch navigation.page {
        case .welcome: WelcomeView(navigation: navigation)
        case .home: HomeView()
        case .dictionary: DictionaryView()
        case .snippets: SnippetsView()
        case .style: StyleView()
        case .ai: AIView()
        case .settings: SettingsView(navigation: navigation)
        }
    }
}

private struct UndoToast: View {
    let notice: AppModel.UndoNotice

    var body: some View {
        HStack(spacing: 14) {
            Text(notice.message).font(Typeface.control).foregroundStyle(Palette.barInk).lineLimit(1)
            Button("Undo") { AppModel.shared.undo(notice.id) }
                .buttonStyle(.plain)
                .font(Typeface.controlStrong)
                .foregroundStyle(Palette.barInk)
        }
        .padding(.horizontal, 16)
        .frame(height: 38)
        .background(Capsule(style: .continuous).fill(Palette.barFill))
        .overlay(Capsule(style: .continuous).strokeBorder(Palette.barInk.opacity(0.14)))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }
}

private struct Sidebar: View {
    @Bindable var navigation: HubNavigation
    @State private var app = AppModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Image(nsImage: StatusIcon.image).renderingMode(.template).foregroundStyle(Palette.ink)
                Text("Utter").font(Typeface.serif(21, weight: .bold)).foregroundStyle(Palette.ink)
            }
            .padding(.leading, 10)
            .padding(.top, 46)
            .padding(.bottom, 22)

            if needsSetup {
                item(.welcome)
                    .padding(.bottom, 8)
            }
            ForEach(HubPage.sidebar) { item($0) }
            Spacer()
            status
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 16)
        .frame(width: 204)
        .frame(maxHeight: .infinity)
        .background(Palette.paperDeep)
    }

    private var needsSetup: Bool { !app.settings.onboarded || !app.accessibilityGranted || !app.microphoneGranted }

    private func item(_ page: HubPage) -> some View {
        let selected = navigation.page == page
        return Button { navigation.page = page } label: {
            HStack(spacing: 10) {
                Image(systemName: page.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                    .foregroundStyle(selected ? Palette.ink : Palette.inkSoft)
                Text(page.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(Palette.ink)
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? Palette.paperRaised : .clear))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(selected ? Palette.rule : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcut(for: page))
    }

    private func shortcut(for page: HubPage) -> KeyboardShortcut? {
        guard let index = HubPage.sidebar.firstIndex(of: page) else { return nil }
        return KeyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
    }

    private var status: some View {
        let ready = app.hotkeyActive && app.microphoneGranted
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(ready ? Palette.ready : Palette.caution).frame(width: 7, height: 7)
                Text(ready ? "Ready to dictate" : "Setup unfinished").font(Typeface.meta).foregroundStyle(Palette.ink)
            }
            if ready {
                HStack(spacing: 5) {
                    Text("Hold").font(Typeface.meta).foregroundStyle(Palette.inkSoft)
                    KeyCap(label: app.settings.trigger.capLabel)
                    Text("anywhere").font(Typeface.meta).foregroundStyle(Palette.inkSoft)
                }
            }
        }
        .padding(.leading, 10)
    }
}

/// Scrolling page body with the hub's measure: left aligned, never wider than reads well.
struct PageScroll<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) { content }
                .frame(maxWidth: 660, alignment: .leading)
                .padding(.horizontal, 44)
                .padding(.top, 52)
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.automatic)
    }
}
