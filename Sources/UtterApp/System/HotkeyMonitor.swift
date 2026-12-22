import AppKit
import CoreGraphics
import UtterCore

/// Watches the keyboard through a session event tap. It needs Accessibility access,
/// because it swallows the keys it handles (a recorded key like ⌥ Space, Esc while dictating, ⌃⌘V, Space for hands-free).
final class HotkeyMonitor {
    enum Event {
        case triggerDown
        case triggerUp
        case handsFree
        case commandMode
        case cancel
        case pasteLast
        case copyLast
        case transform(Int)
        /// The trigger was held as a modifier for another key, so it was not a dictation.
        case interrupted
    }

    var trigger: DictationKey = .fn { didSet { if trigger != oldValue { triggerHeld = false } } }
    /// While the key picker is listening, every key goes to it untouched.
    var paused = false { didSet { if paused { triggerHeld = false } } }
    var transformShortcuts = true
    var commandModeEnabled = true
    var isDictating: () -> Bool = { false }
    var onEvent: (Event) -> Void = { _ in }

    /// Marks events Utter posts itself (the paste), so the tap lets them through untouched.
    static let syntheticMarker: Int64 = 0x5554_5452

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var triggerHeld = false
    private var triggerUsedAsModifier = false
    private var lastTriggerDown: Date = .distantPast
    private var lastTriggerUp: Date = .distantPast

    var isRunning: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
            return monitor.handle(type: type, event: event)
        }, userInfo: refcon) else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    private func emit(_ event: Event) {
        DispatchQueue.main.async { self.onEvent(event) }
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticMarker { return Unmanaged.passUnretained(event) }
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags

        if paused { return Unmanaged.passUnretained(event) }

        switch type {
        case .flagsChanged:
            if trigger.isModifiersOnly {
                let held = ModifierKey.held(in: flags.rawValue)
                let required = Set(trigger.modifiers)
                let isTriggerKey = ModifierKey(keyCode: keyCode).map(required.contains) ?? false
                if !triggerHeld, isTriggerKey, required.isSubset(of: held) {
                    pressTrigger(flags)
                    return Unmanaged.passUnretained(event)
                }
                if triggerHeld, !required.isSubset(of: held) {
                    releaseTrigger()
                    return Unmanaged.passUnretained(event)
                }
            }
            if triggerHeld, commandModeEnabled, flags.contains(.maskControl), !trigger.usesControl {
                emit(.commandMode)
            }
            return Unmanaged.passUnretained(event)

        case .keyDown:
            if let code = trigger.keyCode, keyCode == code {
                if triggerHeld { return nil }
                let families = Set(ModifierFamily.allCases.filter { flags.rawValue & $0.mask != 0 }).subtracting([.fn])
                if families == trigger.families.subtracting([.fn]) {
                    pressTrigger(flags)
                    return nil
                }
                return Unmanaged.passUnretained(event)
            }
            if triggerHeld {
                if trigger.isModifiersOnly, keyCode == 49 {
                    emit(.handsFree)
                    return nil
                }
                if trigger.isModifiersOnly { triggerUsedAsModifier = true }
                return Unmanaged.passUnretained(event)
            }
            if keyCode == 53, isDictating() {
                emit(.cancel)
                return nil
            }
            let mods = flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
            if mods == [.maskControl, .maskCommand] {
                if keyCode == 9 { emit(.pasteLast); return nil }
                if keyCode == 8 { emit(.copyLast); return nil }
            }
            if transformShortcuts, mods == [.maskAlternate], let digit = [18: 1, 19: 2, 20: 3, 21: 4][Int(keyCode)] {
                emit(.transform(digit))
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .keyUp:
            if let code = trigger.keyCode, keyCode == code, triggerHeld {
                releaseTrigger()
                return nil
            }
            if triggerHeld, trigger.isModifiersOnly, keyCode == 49 { return nil }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func pressTrigger(_ flags: CGEventFlags) {
        triggerHeld = true
        triggerUsedAsModifier = false
        let now = Date()
        let quickSecondTap = now.timeIntervalSince(lastTriggerUp) < 0.3 && lastTriggerUp.timeIntervalSince(lastTriggerDown) < 0.3
        lastTriggerDown = now
        emit(quickSecondTap ? .handsFree : .triggerDown)
        if commandModeEnabled, flags.contains(.maskControl), !trigger.usesControl { emit(.commandMode) }
    }

    private func releaseTrigger() {
        triggerHeld = false
        lastTriggerUp = Date()
        emit(triggerUsedAsModifier ? .interrupted : .triggerUp)
    }
}
