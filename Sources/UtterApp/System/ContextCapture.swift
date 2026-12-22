import AppKit
import ApplicationServices
import UtterCore

/// What was in front of the user when they started talking.
struct CapturedContext {
    var context: DictationContext
    var pid: pid_t?
    var focused: AXUIElement?
    /// nil when the app's accessibility tree could not be read, so Utter cannot tell.
    var editable: Bool?
    var isSecure: Bool
}

enum ContextCapture {
    private static var electronPIDs = Set<pid_t>()
    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    static func capture() -> CapturedContext {
        let app = NSWorkspace.shared.frontmostApplication
        var context = DictationContext(appName: app?.localizedName, bundleID: app?.bundleIdentifier)
        guard let app, AXIsProcessTrusted() else { return CapturedContext(context: context, pid: app?.processIdentifier, editable: nil, isSecure: false) }

        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        enableElectronAccessibility(app: app, element: appElement)

        if let window: AXUIElement = attribute(appElement, kAXFocusedWindowAttribute) {
            context.windowTitle = attribute(window, kAXTitleAttribute)
        }
        guard let focused: AXUIElement = attribute(appElement, kAXFocusedUIElementAttribute) else {
            return CapturedContext(context: context, pid: app.processIdentifier, editable: nil, isSecure: false)
        }
        let role: String? = attribute(focused, kAXRoleAttribute)
        let subrole: String? = attribute(focused, kAXSubroleAttribute)
        context.fieldRole = role
        let isSecure = role == "AXSecureTextField" || subrole == "AXSecureTextField"
        context.url = webURL(from: focused)
        if isSecure { return CapturedContext(context: context, pid: app.processIdentifier, focused: focused, editable: true, isSecure: true) }

        var settable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(focused, kAXValueAttribute as CFString, &settable)
        let editableFlag: Bool? = attribute(focused, "AXEditable")
        let editable = textRoles.contains(role ?? "") || settable.boolValue || editableFlag == true

        if let value: String = attribute(focused, kAXValueAttribute), let range = selectedRange(focused) {
            let ns = value as NSString
            let start = max(0, min(range.location, ns.length))
            let end = max(start, min(range.location + range.length, ns.length))
            context.textBeforeCursor = tail(ns.substring(to: start), 800)
            context.textAfterCursor = head(ns.substring(from: end), 240)
            if end > start { context.selectedText = ns.substring(with: NSRange(location: start, length: end - start)) }
        }
        if context.selectedText == nil, let selected: String = attribute(focused, kAXSelectedTextAttribute), !selected.isEmpty {
            context.selectedText = selected
        }
        return CapturedContext(context: context, pid: app.processIdentifier, focused: focused, editable: editable, isSecure: false)
    }

    /// Proper nouns visible in the focused window, so names on screen get spelled the way
    /// the screen spells them. Bounded so a huge window cannot stall dictation.
    static func screenNames(pid: pid_t, budget: TimeInterval = 0.12) -> [String] {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.1)
        guard let window: AXUIElement = attribute(appElement, kAXFocusedWindowAttribute) else { return [] }
        let deadline = Date().addingTimeInterval(budget)
        var queue: [AXUIElement] = [window]
        var visited = 0
        var counts: [String: Int] = [:]
        while !queue.isEmpty, visited < 900, Date() < deadline {
            let element = queue.removeFirst()
            visited += 1
            for key in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
                if let text: String = attribute(element, key), text.count < 300 { collectNames(text, into: &counts) }
            }
            if let children: [AXUIElement] = attribute(element, kAXChildrenAttribute) { queue.append(contentsOf: children.prefix(60)) }
        }
        return counts.sorted { $0.value > $1.value }.prefix(40).map(\.key)
    }

    private static func collectNames(_ text: String, into counts: inout [String: Int]) {
        let pattern = try! NSRegularExpression(pattern: "\\b[A-Z][a-z]+(?:[A-Z][a-z]+)*\\b|\\b[A-Z]{2,}[a-z]*\\b")
        let ns = text as NSString
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let word = ns.substring(with: match.range)
            guard word.count >= 3, word.count <= 24, !TextRules.commonWords.contains(word.lowercased()) else { continue }
            let start = match.range.location
            let sentenceStart = start == 0 || ns.substring(to: start).trimmingCharacters(in: .whitespaces).last.map { ".!?:\n".contains($0) } ?? true
            if sentenceStart, NSSpellChecker.shared.checkSpelling(of: word.lowercased(), startingAt: 0).location == NSNotFound { continue }
            counts[word, default: 0] += 1
        }
    }

    private static func enableElectronAccessibility(app: NSRunningApplication, element: AXUIElement) {
        guard !electronPIDs.contains(app.processIdentifier), let url = app.bundleURL else { return }
        let framework = url.appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
        guard FileManager.default.fileExists(atPath: framework.path) else { return }
        electronPIDs.insert(app.processIdentifier)
        AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    private static func webURL(from element: AXUIElement) -> String? {
        var current: AXUIElement? = element
        for _ in 0..<40 {
            guard let node = current else { return nil }
            if (attribute(node, kAXRoleAttribute) as String?) == "AXWebArea" {
                if let url: URL = attribute(node, "AXURL") { return url.absoluteString }
                if let url: String = attribute(node, "AXURL") { return url }
                return nil
            }
            current = attribute(node, kAXParentAttribute)
        }
        return nil
    }

    static func selectedRange(_ element: AXUIElement) -> CFRange? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &raw) == .success,
              let value = raw, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return range
    }

    static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value else { return nil }
        if T.self == AXUIElement.self {
            guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! T)
        }
        if T.self == [AXUIElement].self {
            guard let array = value as? [AnyObject] else { return nil }
            return array.compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil } as? T
        }
        return value as? T
    }

    private static func tail(_ s: String, _ n: Int) -> String { s.count > n ? String(s.suffix(n)) : s }
    private static func head(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) : s }
}
