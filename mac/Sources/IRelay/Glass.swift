import AppKit
import SwiftUI

// Liquid Glass (macOS 26 and later), with the earlier look as a fallback on macOS 13–15.
// `#if compiler(>=6.2)` keeps the project building with SDKs from before Liquid Glass
// (Xcode 16 and older), where these APIs don't exist at all.

/// Groups glass cards so they blend and morph together, as Apple recommends.
struct GlassGroup<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 10) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

extension View {
    /// A padded card of Liquid Glass; a rounded material card on older macOS.
    @ViewBuilder
    func glassCard(cornerRadius: CGFloat = 16) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            padding(12).glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        #else
        padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        #endif
    }

    /// Glass buttons; `prominent` for the one main action. Bordered buttons on older macOS.
    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
        #else
        if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        #endif
    }
}

/// Rounds the corners of the window a view sits in. MenuBarExtra gives no SwiftUI handle on its
/// panel, so this reaches the hosting NSWindow and rounds the layer that draws its background.
struct RoundedWindowCorners: NSViewRepresentable {
    var radius: CGFloat

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { apply(to: view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { apply(to: view.window) }
    }

    private func apply(to window: NSWindow?) {
        guard let window, let content = window.contentView else { return }
        window.isOpaque = false
        window.backgroundColor = .clear
        // The frame view behind the content draws the panel's material: round both.
        for layerView in [content.superview, content].compactMap({ $0 }) {
            layerView.wantsLayer = true
            layerView.layer?.cornerRadius = radius
            layerView.layer?.cornerCurve = .continuous
            layerView.layer?.masksToBounds = true
        }
        window.invalidateShadow()
    }
}

extension View {
    /// Round the window this view is shown in (used for the menu-bar panel).
    func roundedWindow(radius: CGFloat = 18) -> some View {
        background(RoundedWindowCorners(radius: radius))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}
