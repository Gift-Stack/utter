import AppKit
import SwiftUI
import UtterCore

/// Steno-pad palette: eye-ease green paper, blue-black ink, and the pad's red margin rule.
enum Palette {
    static let paper = adaptive(light: 0xEFF2E6, dark: 0x171B22)
    static let paperDeep = adaptive(light: 0xE4E9D8, dark: 0x1F242D)
    static let paperRaised = adaptive(light: 0xF7F9F1, dark: 0x232933)
    static let rule = adaptive(light: 0xCFD8BF, dark: 0x2E3542)
    static let ink = adaptive(light: 0x1B2335, dark: 0xE8ECE0)
    static let inkSoft = adaptive(light: 0x5B6577, dark: 0x9AA3B2)
    static let inkFaint = adaptive(light: 0x737C8A, dark: 0x7A8494)
    static let margin = adaptive(light: 0xC23B4E, dark: 0xE0566A)
    static let ready = adaptive(light: 0x2A7050, dark: 0x5DBB8A)
    static let caution = adaptive(light: 0x8A5D0C, dark: 0xD9A441)

    static let barFill = Color(hex: 0x121722)
    static let barInk = Color(hex: 0xEFF2E6)

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) { self.init(nsColor: NSColor(hex: hex, alpha: opacity)) }
}

/// Charter for anything the user wrote or reads as prose; the system face for controls.
enum Typeface {
    static func serif(_ size: CGFloat, weight: Font.Weight = .regular, italic: Bool = false) -> Font {
        let name: String = switch (weight, italic) {
        case (.bold, false), (.semibold, false): "Charter-Bold"
        case (.bold, true), (.semibold, true): "Charter-BoldItalic"
        case (.black, _), (.heavy, _): "Charter-Black"
        case (_, true): "Charter-Italic"
        default: "Charter-Roman"
        }
        if NSFont(name: name, size: size) != nil { return .custom(name, fixedSize: size) }
        return .system(size: size, weight: weight, design: .serif)
    }

    static let title = serif(30)
    static let heading = serif(20)
    static let prose = serif(16)
    static let proseSmall = serif(14)
    static let control = Font.system(size: 13)
    static let controlStrong = Font.system(size: 13, weight: .semibold)
    static let meta = Font.system(size: 11.5)
}

enum Motion {
    static var reduce: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var reveal: Animation { reduce ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.86) }
    static var quick: Animation { .easeOut(duration: reduce ? 0.12 : 0.22) }
}

/// The real app icon of the vendor behind a provider, read from the copy installed on this Mac.
enum ProviderIcon {
    private static var cache: [ProviderID: NSImage] = [:]

    static func nsImage(for id: ProviderID, size: CGFloat) -> NSImage? {
        if let cached = cache[id] { return resized(cached, size) }
        for bundle in id.iconBundleIDs {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
                let icon = NSWorkspace.shared.icon(forFile: url.path)
                cache[id] = icon
                return resized(icon, size)
            }
        }
        return nil
    }

    private static func resized(_ image: NSImage, _ size: CGFloat) -> NSImage {
        let copy = image.copy() as! NSImage
        copy.size = NSSize(width: size, height: size)
        return copy
    }

    static var missingLogos: [ProviderID] { ProviderID.allCases.filter { nsImage(for: $0, size: 16) == nil } }
}

struct ProviderMark: View {
    let id: ProviderID
    var size: CGFloat = 28

    var body: some View {
        if let image = ProviderIcon.nsImage(for: id, size: size) {
            Image(nsImage: image).resizable().frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(Palette.paperDeep)
                .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).strokeBorder(Palette.rule))
                .overlay(Text(lettermark).font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(Palette.inkSoft))
                .frame(width: size, height: size)
        }
    }

    private var lettermark: String {
        switch id {
        case .groqAPI: "G"
        case .openRouterAPI: "OR"
        case .lmStudio: "LM"
        default: String(id.displayName.prefix(1))
        }
    }
}

/// A key cap, drawn the way the key looks on the keyboard.
struct KeyCap: View {
    let label: String
    var body: some View {
        Text(label)
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 7)
            .frame(minWidth: 24, minHeight: 22)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.paperRaised))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.rule))
            .shadow(color: Palette.rule, radius: 0, y: 1.5)
    }
}

struct InkButtonStyle: ButtonStyle {
    var prominent = false
    func makeBody(configuration: Configuration) -> some View {
        InkButton(configuration: configuration, prominent: prominent)
    }
}

private struct InkButton: View {
    let configuration: ButtonStyle.Configuration
    let prominent: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .font(Typeface.controlStrong)
            .foregroundStyle(prominent ? Palette.paper : Palette.ink)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(prominent ? Palette.ink : Palette.paperRaised)
            )
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(prominent ? .clear : Palette.rule))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
            .contentShape(Rectangle())
            .animation(Motion.quick, value: isEnabled)
    }
}

/// A page heading in the hub: one serif title and, when needed, one line under it.
struct PageHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Typeface.title).foregroundStyle(Palette.ink)
            if let subtitle {
                Text(subtitle).font(Typeface.control).foregroundStyle(Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One row of a settings group: a label with an explanation, and its control on the right.
struct SettingRow<Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var control: Control

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Typeface.control).foregroundStyle(Palette.ink)
                if let detail {
                    Text(detail).font(Typeface.meta).foregroundStyle(Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control
        }
        .padding(.vertical, 10)
    }
}

/// A group of rows on a raised sheet of paper, separated by the pad's ruling lines.
struct SettingGroup<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink)
            }
            VStack(spacing: 0) {
                _VariadicView.Tree(RuledLayout()) { content }
            }
            .padding(.horizontal, 16)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.paperRaised))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.rule))
        }
    }
}

private struct RuledLayout: _VariadicView_MultiViewRoot {
    func body(children: _VariadicView.Children) -> some View {
        let last = children.last?.id
        ForEach(children) { child in
            child
            if child.id != last { Rectangle().fill(Palette.rule).frame(height: 1) }
        }
    }
}
