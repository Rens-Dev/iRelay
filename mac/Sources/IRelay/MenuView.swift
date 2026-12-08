import AppKit
import RelayCore
import SwiftUI

/// The panel's content: a title row, a status row, the pairing code when there is one,
/// and a row of icon buttons, separated by thin lines.
struct MenuView: View {
    @EnvironmentObject var model: AppModel
    /// Hides the panel (before opening a window or an alert).
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            separator
            statusRow
            if let pairing = model.pairing, let expires = model.pairingExpires, expires > Date() {
                separator
                pairingRow(pairing, expires: expires)
            }
            if let message = model.message {
                separator
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
            }
            separator
            toolbar
        }
        .frame(width: 320)
    }

    // MARK: - Rows

    private var header: some View {
        HStack(spacing: 12) {
            // The app's own icon (Resources/AppIcon.png, bundled as AppIcon.icns).
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 30, height: 30)
                .accessibilityHidden(true)
            Text("iRelay — \(model.macName)")
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var statusRow: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(.quaternary).frame(width: 34, height: 34)
                Image(systemName: statusSymbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(statusColor)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(statusTitle).font(.system(size: 14))
                if let detail = statusDetail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func pairingRow(_ pairing: ServerAPI.PairingCode, expires: Date) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Code for Claude's linking page").font(.caption).foregroundStyle(.secondary)
                Text(pairing.display)
                    .font(.system(size: 24, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                Text("Works once, until \(expires.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            iconButton("doc.on.doc", help: "Copy code") { model.copyPairingCode() }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var toolbar: some View {
        HStack(spacing: 14) {
            Spacer()
            iconButton("link", help: "Link Claude: show a pairing code") {
                Task { await model.getPairingCode() }
            }
            .disabled(model.busy)
            iconButton("folder", help: "Open iCloud Drive") {
                close()
                model.openICloudDrive()
            }
            iconButton("square.grid.2x2", help: "Choose app folders") {
                close()
                AppFoldersWindow.show(model: model)
            }
            Menu {
                Toggle("Open at Login", isOn: Binding(get: { model.startsAtLogin }, set: { model.setStartsAtLogin($0) }))
                Divider()
                Button("Unlink This Mac from Claude…") {
                    close()
                    confirmUnlink()
                }
                .disabled(model.busy)
                Divider()
                Text("iRelay \(AppModel.version)")
                Button("Quit iRelay") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 16, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    // MARK: - Pieces

    private var separator: some View {
        Divider().padding(.horizontal, 18)
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .regular))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
    }

    // MARK: - Status

    private var statusTitle: String {
        switch model.state {
        case .connected: return "Connected"
        case .connecting, .stopped: return "Connecting…"
        case .offline: return "Offline"
        case .needsUpdate: return "Update needed"
        case .unlinked: return "Not linked"
        }
    }

    private var statusDetail: String? {
        switch model.state {
        case .connected: return "Claude can reach your iCloud Drive"
        case .offline(let reason): return "\(reason). Retrying."
        case .needsUpdate: return "Download the latest iRelay"
        case .unlinked: return "Click the link icon to connect Claude"
        default: return nil
        }
    }

    private var statusSymbol: String {
        switch model.state {
        case .connected: return "checkmark"
        case .connecting, .stopped: return "arrow.triangle.2.circlepath"
        default: return "exclamationmark"
        }
    }

    private var statusColor: Color {
        switch model.state {
        case .connected: return .green
        case .connecting, .stopped: return .orange
        default: return .red
        }
    }

    private func confirmUnlink() {
        let alert = NSAlert()
        alert.messageText = "Unlink this Mac?"
        alert.informativeText = "Every Claude connection to this Mac stops working. You can link again with a new code."
        alert.addButton(withTitle: "Unlink")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            Task { await model.unlink() }
        }
    }
}
