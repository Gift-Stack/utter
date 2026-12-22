import Foundation

/// One physical modifier key. Left and right are separate keys, so holding right ⌥ to talk
/// leaves left ⌥ free for typing accents.
public enum ModifierKey: String, Codable, CaseIterable, Sendable, Comparable {
    case fn
    case leftControl, rightControl
    case leftOption, rightOption
    case leftShift, rightShift
    case leftCommand, rightCommand

    /// Virtual key code macOS reports in flagsChanged events for this key.
    public var keyCode: UInt16 {
        switch self {
        case .fn: 63
        case .leftControl: 59
        case .rightControl: 62
        case .leftOption: 58
        case .rightOption: 61
        case .leftShift: 56
        case .rightShift: 60
        case .leftCommand: 55
        case .rightCommand: 54
        }
    }

    public init?(keyCode: UInt16) {
        guard let key = Self.allCases.first(where: { $0.keyCode == keyCode }) else { return nil }
        self = key
    }

    /// Which one of a left/right pair is held is only in the device-dependent bits of the
    /// event flags (IOLLEvent.h). fn has no side and uses the Secondary Fn flag.
    public var deviceMask: UInt64 {
        switch self {
        case .fn: 0x80_0000
        case .leftControl: 0x1
        case .rightControl: 0x2000
        case .leftShift: 0x2
        case .rightShift: 0x4
        case .leftCommand: 0x8
        case .rightCommand: 0x10
        case .leftOption: 0x20
        case .rightOption: 0x40
        }
    }

    /// The side-blind flag macOS also sets: control, option, shift, command or fn.
    public var family: ModifierFamily {
        switch self {
        case .fn: .fn
        case .leftControl, .rightControl: .control
        case .leftOption, .rightOption: .option
        case .leftShift, .rightShift: .shift
        case .leftCommand, .rightCommand: .command
        }
    }

    public var isRightHand: Bool { [.rightControl, .rightOption, .rightShift, .rightCommand].contains(self) }

    /// The keys held, read from a flags value that carries the device-dependent bits.
    public static func held(in rawFlags: UInt64) -> Set<ModifierKey> {
        var keys = Set(allCases.filter { $0 != .fn && rawFlags & $0.deviceMask != 0 })
        if rawFlags & ModifierKey.fn.deviceMask != 0 { keys.insert(.fn) }
        // Some keyboards and remote sessions set only the side-blind flag; count those as the left key.
        for family in ModifierFamily.allCases where family != .fn && rawFlags & family.mask != 0 {
            if !keys.contains(where: { $0.family == family }), let left = family.leftKey { keys.insert(left) }
        }
        return keys
    }

    public static func < (a: ModifierKey, b: ModifierKey) -> Bool { a.order < b.order }

    /// The order macOS draws modifiers in: fn ⌃ ⌥ ⇧ ⌘.
    private var order: Int { Self.allCases.firstIndex(of: self)! }
}

public enum ModifierFamily: String, Codable, CaseIterable, Sendable, Comparable {
    case fn, control, option, shift, command

    public var symbol: String {
        switch self {
        case .fn: "fn"
        case .control: "⌃"
        case .option: "⌥"
        case .shift: "⇧"
        case .command: "⌘"
        }
    }

    public var mask: UInt64 {
        switch self {
        case .fn: 0x80_0000
        case .control: 0x4_0000
        case .option: 0x8_0000
        case .shift: 0x2_0000
        case .command: 0x10_0000
        }
    }

    var leftKey: ModifierKey? {
        switch self {
        case .fn: nil
        case .control: .leftControl
        case .option: .leftOption
        case .shift: .leftShift
        case .command: .leftCommand
        }
    }

    public static func < (a: ModifierFamily, b: ModifierFamily) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// The key, or keys held together, that start a dictation. Either modifiers alone
/// (fn, right ⌥, ⌃⌥), or one ordinary key with modifiers (⌥ Space) or without (F5).
public struct DictationKey: Codable, Hashable, Sendable {
    /// For modifiers alone these are the exact keys, sides included. With an ordinary key
    /// only the family counts, so either ⌥ works for ⌥ Space.
    public var modifiers: [ModifierKey]
    public var keyCode: UInt16?
    /// What the ordinary key is called, read from the keyboard layout when it was recorded.
    public var keyName: String?

    public init(modifiers: [ModifierKey], keyCode: UInt16? = nil, keyName: String? = nil) {
        self.modifiers = Array(Set(modifiers)).sorted()
        self.keyCode = keyCode
        self.keyName = keyCode == nil ? nil : (keyName ?? Self.name(forKeyCode: keyCode!))
    }

    public static let fn = DictationKey(modifiers: [.fn])
    public static let rightOption = DictationKey(modifiers: [.rightOption])
    public static let rightCommand = DictationKey(modifiers: [.rightCommand])
    public static let rightControl = DictationKey(modifiers: [.rightControl])

    /// Names used before keys could be recorded, still accepted by `utter config trigger` and the self-test.
    public init?(legacyName: String) {
        switch legacyName {
        case "fn": self = .fn
        case "rightOption": self = .rightOption
        case "rightCommand": self = .rightCommand
        case "rightControl": self = .rightControl
        default: return nil
        }
    }

    public var isModifiersOnly: Bool { keyCode == nil }
    public var families: Set<ModifierFamily> { Set(modifiers.map(\.family)) }
    public var usesControl: Bool { families.contains(.control) }
    public var usesSpace: Bool { keyCode == 49 }

    /// Each key as it would be printed on a key cap, in the order macOS draws them.
    public var caps: [String] {
        if let keyCode {
            let mods = families.sorted().map(\.symbol)
            return mods + [keyName ?? Self.name(forKeyCode: keyCode)]
        }
        if modifiers.count == 1, let only = modifiers.first {
            if only == .fn { return ["fn"] }
            return ["\(only.isRightHand ? "right" : "left") \(only.family.symbol)"]
        }
        let sides = Set(modifiers.filter { $0 != .fn }.map(\.isRightHand))
        let allRight = sides == [true]
        return modifiers.map { key in
            key == .fn ? "fn" : (allRight || sides.count > 1) && key.isRightHand ? "right \(key.family.symbol)" : key.family.symbol
        }
    }

    /// One line for menus and logs, e.g. "right ⌥" or "⌥ Space".
    public var label: String { caps.joined(separator: " ") }

    /// Why this key would get in the way of typing, or nil when it is a good choice.
    public var problem: String? {
        if let keyCode {
            let mods = families.subtracting([.fn])
            if mods.isEmpty, !Self.isFunctionKey(keyCode) {
                let name = keyName ?? Self.name(forKeyCode: keyCode)
                let does = Self.namedKeys[keyCode] == nil || keyCode == 49 ? "types text" : "already does something"
                return "On its own, \(name) \(does). Hold ⌃ or ⌥ with it, like ⌥\u{00A0}Space, or pick fn or a right-hand key."
            }
            if mods == [.shift] { return "Shift with a key types a capital. Add ⌃ or ⌥, or pick fn or a right-hand key." }
            if keyCode == 53 { return "Esc cancels a dictation, so it can't start one." }
            return nil
        }
        if families == [.shift] { return "Shift goes with every capital letter, so Utter would start listening all the time. Pick another key." }
        return nil
    }

    /// A softer note: it works, but may sometimes start a dictation by accident.
    public var caution: String? {
        guard problem == nil else { return nil }
        if isModifiersOnly, modifiers.count == 1, let only = modifiers.first, only != .fn, !only.isRightHand {
            return "Left \(only.family.symbol) is part of shortcuts like \(only.family.symbol)C, so Utter may start listening for a moment when you use them. A right-hand key avoids that."
        }
        if let keyCode, families.subtracting([.fn]) == [.command] {
            return "Apps use ⌘\(keyName ?? Self.name(forKeyCode: keyCode)) too, and Utter will take it over everywhere."
        }
        return nil
    }

    public static func isFunctionKey(_ keyCode: UInt16) -> Bool { functionKeys[keyCode] != nil }

    private static let functionKeys: [UInt16: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
    ]

    private static let namedKeys: [UInt16: String] = [
        49: "Space", 36: "Return", 76: "Enter", 48: "Tab", 51: "Delete", 117: "⌦", 53: "Esc",
        123: "←", 124: "→", 125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "Page Up", 121: "Page Down",
    ]

    /// A name for keys whose cap has no letter on it; letters come from the layout at record time.
    public static func name(forKeyCode keyCode: UInt16) -> String {
        functionKeys[keyCode] ?? namedKeys[keyCode] ?? "Key \(keyCode)"
    }

    public static func fixedName(forKeyCode keyCode: UInt16) -> String? {
        functionKeys[keyCode] ?? namedKeys[keyCode]
    }
}
