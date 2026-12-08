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
    func glassCard(cornerRadius: CGFloat = 14) -> some View {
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
