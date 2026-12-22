import Foundation

public enum AppClassifier {
    static let personal: Set<String> = [
        "com.apple.MobileSMS", "net.whatsapp.WhatsApp", "desktop.WhatsApp", "ru.keepcoder.Telegram",
        "com.tdesktop.Telegram", "org.whispersystems.signal-desktop", "com.facebook.archon",
        "com.facebook.archon.developerID", "com.apple.FaceTime", "com.instagram.desktop",
    ]

    static let work: Set<String> = [
        "com.tinyspeck.slackmacgap", "com.microsoft.teams", "com.microsoft.teams2", "com.hnc.Discord",
        "com.linear", "com.google.Chat", "us.zoom.xos", "com.webex.meetingmanager", "notion.id",
        "com.figma.Desktop", "com.atlassian.trello", "com.basecamp.bc3-mac",
    ]

    static let email: Set<String> = [
        "com.apple.mail", "com.microsoft.Outlook", "com.readdle.smartemail-Mac", "com.superhuman.electron",
        "com.mimestream.Mimestream", "it.bloop.airmail2", "com.freron.MailMate", "com.canarymail.mac",
        "io.missive.desktop", "com.spike.mail", "com.hey.app.desktop",
    ]

    static let codeEditors: Set<String> = [
        "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92",
        "com.exafunction.windsurf", "dev.zed.Zed", "dev.zed.Zed-Preview", "com.sublimetext.4", "com.jetbrains.intellij",
        "com.jetbrains.WebStorm", "com.jetbrains.pycharm", "com.jetbrains.goland", "com.google.android.studio",
        "com.vscodium", "com.panic.Nova", "com.anthropic.claudefordesktop", "com.openai.codex",
    ]

    static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "io.alacritty", "co.zeit.hyper", "com.github.wez.wezterm",
    ]

    static let emailHosts = ["mail.google.com", "outlook.live.com", "outlook.office.com", "mail.yahoo.com", "app.hey.com", "mail.proton.me", "superhuman.com"]
    static let workHosts = ["app.slack.com", "teams.microsoft.com", "discord.com", "linear.app", "chat.google.com", "notion.so"]
    static let personalHosts = ["web.whatsapp.com", "web.telegram.org", "messenger.com", "instagram.com/direct"]

    public static func category(bundleID: String?, appName: String?, windowTitle: String?, url: String?) -> AppCategory {
        if let bundleID {
            if personal.contains(bundleID) { return .personal }
            if work.contains(bundleID) { return .work }
            if email.contains(bundleID) { return .email }
        }
        let haystack = [url, windowTitle].compactMap { $0?.lowercased() }.joined(separator: " ")
        if !haystack.isEmpty {
            if emailHosts.contains(where: haystack.contains) || haystack.contains("gmail") || haystack.contains("inbox") { return .email }
            if workHosts.contains(where: haystack.contains) || haystack.contains("slack") { return .work }
            if personalHosts.contains(where: haystack.contains) || haystack.contains("whatsapp") { return .personal }
        }
        return .other
    }

    public static func isCodeEditor(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return codeEditors.contains(bundleID) || bundleID.hasPrefix("com.jetbrains.")
    }

    public static func isTerminal(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return terminals.contains(bundleID)
    }
}
