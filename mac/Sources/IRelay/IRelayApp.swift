import AppKit
import Combine
import RelayCore
import SwiftUI

@main
struct IRelayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    // The menu-bar item and its panel are AppKit (see AppDelegate); this app has no windows of its own.
    var body: some Scene {
        Settings { EmptyView() }
    }
}

/// Owns the menu-bar item and the rounded panel it opens, like OneDrive's or Dropbox's.
/// MenuBarExtra can't round or restyle its window, so the panel is built by hand.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var statusItem: NSStatusItem?
    private var panel: MenuPanel?
    private var subscriptions = Set<AnyCancellable>()
    private var clickMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        statusItem = item
        updateIcon(model.state)

        model.$state
            .sink { [weak self] state in Task { @MainActor in self?.updateIcon(state) } }
            .store(in: &subscriptions)
        // The panel's height follows its content (a pairing code or a message appearing).
        model.objectWillChange
            .sink { [weak self] _ in Task { @MainActor in self?.resizeIfOpen() } }
            .store(in: &subscriptions)

        let menu = MenuView(close: { [weak self] in self?.closePanel() }).environmentObject(model)
        panel = MenuPanel(content: NSHostingView(rootView: menu), cornerRadius: 18)
    }

    private func updateIcon(_ state: RelayState) {
        let name = state == .connected ? "icloud.fill" : "icloud.slash"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "iRelay")
        image?.isTemplate = true
        statusItem?.button?.image = image
    }

    @objc private func togglePanel() {
        if panel?.isVisible == true { closePanel() } else { openPanel() }
    }

    private func openPanel() {
        guard let panel else { return }
        position(panel)
        panel.makeKeyAndOrderFront(nil)
        // Close when the user clicks anywhere outside the panel, like a menu.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.closePanel() }
        }
    }

    func closePanel() {
        panel?.orderOut(nil)
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    private func resizeIfOpen() {
        guard let panel, panel.isVisible else { return }
        position(panel)
    }

    /// Size the panel to its content and hang it just below the menu-bar icon, inside the screen.
    private func position(_ panel: MenuPanel) {
        guard let button = statusItem?.button, let buttonWindow = button.window else { return }
        let size = panel.fittingContentSize()
        let iconFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = buttonWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        var x = iconFrame.midX - size.width / 2
        x = min(max(x, screen.minX + 8), screen.maxX - size.width - 8)
        let y = iconFrame.minY - size.height - 6
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panel.refreshShadow()
    }
}

/// A borderless floating panel with rounded corners: Liquid Glass on macOS 26 and later,
/// the menu material on older versions.
final class MenuPanel: NSPanel {
    private let hostingView: NSView

    init(content: NSView, cornerRadius: CGFloat) {
        hostingView = content
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        let (background, isGlass) = Self.roundedBackground(for: content, cornerRadius: cornerRadius)
        contentView = background
        // The window shadow follows the window's rectangle, which shows as square corners below
        // the rounded panel. Liquid Glass draws its own edge, so it needs none.
        hasShadow = !isGlass
    }

    /// Recompute the shadow from the rounded shape once it's drawn (older macOS only).
    func refreshShadow() {
        guard hasShadow else { return }
        DispatchQueue.main.async { self.invalidateShadow() }
    }

    override var canBecomeKey: Bool { true }

    /// Escape closes the panel.
    override func cancelOperation(_ sender: Any?) {
        orderOut(nil)
    }

    func fittingContentSize() -> NSSize {
        hostingView.layoutSubtreeIfNeeded()
        return hostingView.fittingSize
    }

    private static func roundedBackground(for content: NSView, cornerRadius: CGFloat) -> (NSView, isGlass: Bool) {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.contentView = content
            return (glass, true)
        }
        #endif
        let material = NSVisualEffectView()
        material.material = .menu
        material.blendingMode = .behindWindow
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = cornerRadius
        material.layer?.cornerCurve = .continuous
        material.layer?.masksToBounds = true
        content.frame = material.bounds
        content.autoresizingMask = [.width, .height]
        material.addSubview(content)
        return (material, false)
    }
}
