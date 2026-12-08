import AppKit

// A menu-bar-only app: no Dock icon, no windows at launch. AppDelegate creates the
// menu-bar item and its panel. Top-level code runs on the main thread; assumeIsolated
// tells the compiler so.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
