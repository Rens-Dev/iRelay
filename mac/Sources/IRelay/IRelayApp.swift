import AppKit
import Combine
import RelayCore
import SwiftUI

// The app starts in main.swift with a plain NSApplication: a SwiftUI App with an empty
// Settings scene opened a "Settings" window at launch.

/// Owns the menu-bar item and the rounded panel it opens, like OneDrive's or Dropbox's.
/// MenuBarExtra can't round or restyle its window, so the panel is built by hand.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var statusItem: NSStatusItem?
    private var panel: MenuPanel?
    private var subscriptions = Set<AnyCancellable>()
    private var clickMonitor: Any?
    private var closedByOutsideClick = Date.distantPast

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
        let connected = state == .connected
        // The iRelay folder (Resources/MenuBarIcon*.png); an SF Symbol if the app was built without it.
        let image = NSImage(named: connected ? "MenuBarIcon" : "MenuBarIconOffline")
            ?? NSImage(systemSymbolName: connected ? "folder.fill" : "folder.badge.minus",
                       accessibilityDescription: nil)
        image?.size = NSSize(width: 18, height: 18)
        image?.isTemplate = true // macOS tints it black or white to match the menu bar
        image?.accessibilityDescription = connected ? "iRelay: connected" : "iRelay: offline"
        statusItem?.button?.image = image
    }

    @objc private func togglePanel() {
        if panel?.isVisible == true {
            closePanel()
        } else if Date().timeIntervalSince(closedByOutsideClick) > 0.4 {
            // A click the outside-click monitor just used to close the panel must not reopen it.
            openPanel()
        }
    }

    private func openPanel() {
        guard let panel else { return }
        position(panel)
        panel.makeKeyAndOrderFront(nil)
        // Close when the user clicks anywhere outside the panel, like a menu.
        // Clicks on the menu-bar icon itself are left to togglePanel; otherwise this would close
        // the panel on mouse-down and the icon's action would reopen it on mouse-up.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            let location = NSEvent.mouseLocation
            Task { @MainActor in
                guard let self, !self.isOnStatusItem(location) else { return }
                self.closePanel()
                self.closedByOutsideClick = Date()
            }
        }
    }

    func closePanel() {
        panel?.orderOut(nil)
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    /// Whether a point on screen falls on the menu-bar item: its whole slot, the full height of
    /// the menu bar, which is larger than the icon's own frame.
    private func isOnStatusItem(_ point: NSPoint) -> Bool {
        guard let window = statusItem?.button?.window else { return false }
        return window.frame.contains(point)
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
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false

        // Everything sits in a container clipped to the rounded shape, so nothing underneath
        // can paint the window's square corners. The shadow follows what is drawn, so it is
        // rounded too.
        let clip = NSView()
        clip.wantsLayer = true
        clip.layer?.cornerRadius = cornerRadius
        clip.layer?.cornerCurve = .continuous
        clip.layer?.masksToBounds = true
        clip.layer?.backgroundColor = NSColor.clear.cgColor
        let background = Self.roundedBackground(for: content, cornerRadius: cornerRadius)
        background.frame = clip.bounds
        background.autoresizingMask = [.width, .height]
        clip.addSubview(background)
        contentView = clip
    }

    /// Recompute the shadow from the rounded shape once the new size is drawn.
    func refreshShadow() {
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

    private static func roundedBackground(for content: NSView, cornerRadius: CGFloat) -> NSView {
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.clear.cgColor
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.contentView = content
            return glass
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
        return material
    }
}
