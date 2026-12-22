import AppKit
import SwiftUI
import UtterCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let model = AppModel.shared
    private let hotkeys = HotkeyMonitor()
    private var statusItem: NSStatusItem?
    private var flowBar: FlowBarController?
    private var hub: HubWindowController?
    private var permissionTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Paths.ensure()
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = mainMenu()
        setUpStatusItem()
        flowBar = FlowBarController()
        hub = HubWindowController()

        hotkeys.isDictating = { DictationController.shared.isActive }
        hotkeys.onEvent = { event in DictationController.shared.handle(event) }
        model.onRecordingKeyChange = { [weak self] recording in self?.hotkeys.paused = recording }
        applySettings()
        startHotkeys()

        Task {
            await model.detectProviders()
            await model.checkSpeech()
            if model.speechReady == .ready {
                await AppleTranscriber.shared.preload(engine: model.settings.engine, localeIdentifier: model.settings.localeIdentifier)
            }
        }
        model.store.applyRetention(model.settings.historyRetention)
        observeSettings()

        if SelfTest.isActive {
            Task { await SelfTest.run() }
        } else if !model.settings.onboarded || !model.accessibilityGranted || !model.microphoneGranted {
            hub?.show(page: .welcome)
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await AppModel.shared.detectProviders() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        hub?.show(page: nil)
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "utter" {
            switch url.host {
            case "settings": hub?.show(page: .settings)
            case "dictionary": hub?.show(page: .dictionary)
            default: hub?.show(page: nil)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        ProviderRegistry.shared.shutdown()
        OutputMuter.restore()
    }

    // MARK: Hotkeys and settings

    func startHotkeys() {
        model.refreshPermissions()
        model.hotkeyActive = model.accessibilityGranted && hotkeys.start()
        guard !model.hotkeyActive else { permissionTimer?.invalidate(); permissionTimer = nil; return }
        permissionTimer?.invalidate()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
            Task { @MainActor in
                let delegate = NSApp.delegate as? AppDelegate
                AppModel.shared.refreshPermissions()
                if AppModel.shared.accessibilityGranted { delegate?.startHotkeys() }
            }
        }
    }

    private func applySettings() {
        let settings = model.settings
        hotkeys.trigger = settings.trigger
        hotkeys.transformShortcuts = settings.transformShortcuts
        hotkeys.commandModeEnabled = settings.commandMode
        flowBar?.refresh()
    }

    private func observeSettings() {
        withObservationTracking {
            _ = model.settings
        } onChange: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let before = self.hotkeys.trigger
                self.applySettings()
                if before != self.model.settings.trigger { Log.info("trigger changed to \(self.model.settings.trigger.label)") }
                ProviderRegistry.shared.warmUp(settings: self.model.settings)
                self.observeSettings()
            }
        }
    }

    // MARK: Menu bar

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = StatusIcon.image
        item.button?.toolTip = "Utter"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let settings = model.settings
        let header = NSMenuItem(title: statusLine, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        menu.addItem(item("Open Utter", #selector(openHub), key: ","))
        let paste = item("Paste last dictation", #selector(pasteLast), key: "v")
        paste.keyEquivalentModifierMask = [.control, .command]
        paste.isEnabled = model.lastEntry != nil
        menu.addItem(paste)
        let copy = item("Copy last dictation", #selector(copyLast), key: "c")
        copy.keyEquivalentModifierMask = [.control, .command]
        copy.isEnabled = model.lastEntry != nil
        menu.addItem(copy)
        menu.addItem(.separator())

        let providers = NSMenuItem(title: "AI cleanup", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let auto = item("Automatic", #selector(chooseProvider(_:)))
        auto.representedObject = "auto"
        auto.state = settings.provider == "auto" ? .on : .off
        sub.addItem(auto)
        sub.addItem(.separator())
        for status in model.statuses.sorted(by: { ProviderID.autoOrder.firstIndex(of: $0.id)! < ProviderID.autoOrder.firstIndex(of: $1.id)! }) where status.state.isReady {
            let entry = item(status.id.displayName, #selector(chooseProvider(_:)))
            entry.representedObject = status.id.rawValue
            entry.state = settings.provider == status.id.rawValue ? .on : .off
            entry.image = ProviderIcon.nsImage(for: status.id, size: 16)
            sub.addItem(entry)
        }
        providers.submenu = sub
        menu.addItem(providers)

        let hide = item(BarModel.shared.hidden ? "Show the bar" : "Hide the bar for 1 hour", #selector(toggleBar))
        menu.addItem(hide)
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(openSettings)))
        menu.addItem(item("Quit Utter", #selector(quit), key: "q"))
    }

    private var statusLine: String {
        if !model.accessibilityGranted { return "Needs Accessibility access" }
        if !model.microphoneGranted { return "Needs microphone access" }
        let key = model.settings.trigger.label
        guard let provider = model.activeProvider?.displayName else { return "Hold \(key) to dictate" }
        return "Hold \(key) to dictate, cleaned by \(provider)"
    }

    /// Shown while the hub is open. Without an Edit menu, ⌘C, ⌘V and ⌘A do nothing in text fields.
    private func mainMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            main.addItem(holder)
        }
        func system(_ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            return item
        }
        submenu("Utter", [
            system("About Utter", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            item("Settings…", #selector(openSettings), key: ","),
            .separator(),
            system("Hide Utter", #selector(NSApplication.hide(_:)), "h"),
            item("Quit Utter", #selector(quit), key: "q"),
        ])
        submenu("Edit", [
            system("Undo", Selector(("undo:")), "z"),
            system("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            system("Cut", #selector(NSText.cut(_:)), "x"),
            system("Copy", #selector(NSText.copy(_:)), "c"),
            system("Paste", #selector(NSText.paste(_:)), "v"),
            system("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        submenu("Window", [
            system("Close", #selector(NSWindow.performClose(_:)), "w"),
            system("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        return main
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func openHub() { hub?.show(page: nil) }
    @objc private func openSettings() { hub?.show(page: .settings) }
    @objc private func pasteLast() { DictationController.shared.pasteLast() }
    @objc private func copyLast() { DictationController.shared.handle(.copyLast) }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func chooseProvider(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        model.update { $0.provider = id }
    }

    @objc private func toggleBar() {
        let bar = BarModel.shared
        if bar.hidden {
            bar.hidden = false
            bar.hiddenUntil = nil
        } else {
            bar.hidden = true
            bar.hiddenUntil = Date().addingTimeInterval(3600)
        }
        flowBar?.refresh()
    }
}

enum StatusIcon {
    /// Three rounded bars, the same mark the floating bar draws, as a template image.
    static var image: NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            NSColor.black.setFill()
            let heights: [CGFloat] = [7, 12, 7]
            let width: CGFloat = 2.6, gap: CGFloat = 2.4
            let total = width * 3 + gap * 2
            var x = (rect.width - total) / 2
            for h in heights {
                let bar = NSRect(x: x, y: (rect.height - h) / 2, width: width, height: h)
                NSBezierPath(roundedRect: bar, xRadius: width / 2, yRadius: width / 2).fill()
                x += width + gap
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
