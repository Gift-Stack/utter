import AppKit
import SwiftUI
import UtterCore

/// A panel that floats over every app and space without ever taking focus, so the app being
/// dictated into keeps its cursor. Clicks pass through everywhere except the bar itself.
final class FlowBarPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class FlowBarController {
    static let size = NSSize(width: 420, height: 320)

    private let panel: FlowBarPanel
    private let bar = BarModel.shared
    private var hitRect: CGRect = .zero
    private var mouseTimer: Timer?
    private var screenObserver: Any?

    init() {
        panel = FlowBarPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.ignoresMouseEvents = true

        let root = FlowBarView { [weak self] rect in self?.hitRect = rect }
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: Self.size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host

        position()
        panel.orderFrontRegardless()
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            Task { @MainActor [weak self] in self?.position() }
        }
        mouseTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        observe()
    }

    func refresh() {
        if let until = bar.hiddenUntil, until < Date() {
            bar.hidden = false
            bar.hiddenUntil = nil
        }
        let active = bar.phase != .idle || bar.notice != nil
        let showIdle = AppModel.shared.settings.showBarWhenIdle && !bar.hidden
        panel.alphaValue = (active || showIdle) ? 1 : 0
    }

    private func observe() {
        withObservationTracking {
            _ = bar.phase
            _ = bar.notice
            _ = bar.hidden
            _ = AppModel.shared.settings.showBarWhenIdle
        } onChange: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.bar.phase != .idle { self.position() }
                self.refresh()
                self.observe()
            }
        }
    }

    /// Bottom centre of the screen the pointer is on, just above the Dock.
    private func position() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let origin = NSPoint(x: visible.midX - Self.size.width / 2, y: visible.minY + 6)
        panel.setFrameOrigin(origin)
    }

    private func tick() {
        guard panel.alphaValue > 0 else {
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            if bar.hovering { bar.hovering = false }
            return
        }
        let mouse = NSEvent.mouseLocation
        let frame = panel.frame
        // SwiftUI reports the rect from the top-left; the screen counts from the bottom-left.
        let rect = CGRect(x: frame.minX + hitRect.minX, y: frame.maxY - hitRect.maxY, width: hitRect.width, height: hitRect.height)
        let inside = rect.insetBy(dx: -4, dy: -4).contains(mouse)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        if bar.hovering != inside { bar.hovering = inside }
    }
}
