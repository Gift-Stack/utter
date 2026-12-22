import Foundation

/// GUI apps on macOS start with a bare PATH and none of the user's shell setup, so
/// CLIs installed through nvm, Homebrew or ~/.local/bin are invisible to them. This
/// resolves the login shell's PATH once and finds real executables on it, skipping
/// shell functions and aliases that wrap them.
public final class ShellEnvironment: @unchecked Sendable {
    public static let shared = ShellEnvironment()

    private let lock = NSLock()
    private var cachedPath: [String]?
    private var cachedVars: [String: String]?

    /// Variables a CLI child may inherit. Everything else, especially CLAUDE_CODE_* and
    /// ANTHROPIC_BASE_URL leaking in from a parent agent session, is dropped because it
    /// silently switches the child into another auth mode.
    static let passthrough = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "TERM",
                              "SSH_AUTH_SOCK", "XDG_CONFIG_HOME", "CODEX_HOME", "GEMINI_CLI_HOME", "NVM_DIR", "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY"]
    public static let apiKeyNames = ["ANTHROPIC_API_KEY", "OPENAI_API_KEY", "GEMINI_API_KEY", "GOOGLE_API_KEY", "GROQ_API_KEY", "OPENROUTER_API_KEY"]

    static var wellKnownDirectories: [String] {
        let home = NSHomeDirectory()
        var dirs = [
            "\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.bun/bin",
            "\(home)/.npm-global/bin", "\(home)/.volta/bin", "\(home)/.asdf/shims", "\(home)/.cargo/bin",
            "\(home)/Library/pnpm", "\(home)/.yarn/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ]
        let nvm = "\(home)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm) {
            dirs += versions.sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }).map { "\(nvm)/\($0)/bin" }
        }
        return dirs
    }

    public var pathEntries: [String] {
        lock.lock(); defer { lock.unlock() }
        if let cachedPath { return cachedPath }
        var entries: [String] = []
        if let loginPath = loginShellValue(script: "printf '%s' \"$PATH\"") {
            entries = loginPath.split(separator: ":").map(String.init)
        }
        for dir in Self.wellKnownDirectories where !entries.contains(dir) { entries.append(dir) }
        cachedPath = entries
        return entries
    }

    /// API keys the user exported in their shell profile.
    public var shellVariables: [String: String] {
        lock.lock(); defer { lock.unlock() }
        if let cachedVars { return cachedVars }
        var vars: [String: String] = [:]
        let names = Self.apiKeyNames
        let script = names.map { "printf '%s=%s\\036' \($0) \"$\($0)\"" }.joined(separator: "; ")
        if let raw = loginShellValue(script: script) {
            for pair in raw.split(separator: "\u{1E}") {
                let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                if parts.count == 2, !parts[1].isEmpty { vars[parts[0]] = parts[1] }
            }
        }
        for name in names where vars[name] == nil {
            if let value = ProcessInfo.processInfo.environment[name], !value.isEmpty { vars[name] = value }
        }
        cachedVars = vars
        return vars
    }

    public func invalidate() {
        lock.lock(); defer { lock.unlock() }
        cachedPath = nil
        cachedVars = nil
    }

    public func which(_ name: String) -> String? {
        let fm = FileManager.default
        for dir in pathEntries {
            let candidate = (dir as NSString).appendingPathComponent(name)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: candidate, isDirectory: &isDir), !isDir.boolValue, fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    /// A minimal, predictable environment for spawning a provider CLI.
    public func childEnvironment(extra: [String: String] = [:]) -> [String: String] {
        let current = ProcessInfo.processInfo.environment
        var env: [String: String] = [:]
        for key in Self.passthrough { if let v = current[key] { env[key] = v } }
        env["HOME"] = env["HOME"] ?? NSHomeDirectory()
        env["PATH"] = pathEntries.joined(separator: ":")
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["NO_COLOR"] = "1"
        env["TERM"] = "dumb"
        for (k, v) in extra { env[k] = v }
        return env
    }

    /// Runs a snippet in the user's login shell and returns what it printed between two
    /// markers, so banners and prompts printed by rc files don't pollute the value.
    private func loginShellValue(script: String) -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let begin = "__UTTER_BEGIN__", end = "__UTTER_END__"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-ilc", "printf '\(begin)'; \(script); printf '\(end)'"]
        var env: [String: String] = ["HOME": NSHomeDirectory(), "USER": NSUserName(), "TERM": "dumb"]
        if let tmp = ProcessInfo.processInfo.environment["TMPDIR"] { env["TMPDIR"] = tmp }
        process.environment = env
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = DispatchTime.now() + 6
        let group = DispatchGroup()
        group.enter()
        var data = Data()
        DispatchQueue.global().async {
            data = out.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        if group.wait(timeout: deadline) == .timedOut {
            process.terminate()
            return nil
        }
        process.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8),
              let start = text.range(of: begin), let stop = text.range(of: end, range: start.upperBound..<text.endIndex)
        else { return nil }
        return String(text[start.upperBound..<stop.lowerBound])
    }
}
