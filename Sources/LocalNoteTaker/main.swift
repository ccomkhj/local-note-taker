import AppKit

// `LocalNoteTaker --transcribe …` and friends run a single task and exit; see DevTools.swift.
if CommandLine.arguments.dropFirst().first?.hasPrefix("--") == true, DevTools.handles(CommandLine.arguments[1]) {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in
        let code = await DevTools.run(Array(CommandLine.arguments.dropFirst()))
        Engine.shared.shutDown(code: code)
        exit(code)
    }
    app.run()
} else {
    let app = NSApplication.shared
    let delegate = MainActor.assumeIsolated { AppDelegate() }
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
