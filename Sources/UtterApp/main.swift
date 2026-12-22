import AppKit

let app = NSApplication.shared
let arguments = CommandLine.arguments
if let flag = arguments.firstIndex(of: "--snapshot"), arguments.count > flag + 1 {
    let folder = URL(fileURLWithPath: (arguments[flag + 1] as NSString).expandingTildeInPath)
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in await Snapshot.run(to: folder) }
    app.run()
} else if arguments.contains("--mic-check") {
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in await SelfTest.micCheck() }
    app.run()
} else {
    MainActor.assumeIsolated { SelfTest.configure(arguments: arguments) }
    let delegate = MainActor.assumeIsolated { AppDelegate() }
    app.delegate = delegate
    app.run()
}
