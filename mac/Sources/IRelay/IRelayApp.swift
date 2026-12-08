import AppKit
import RelayCore
import SwiftUI

@main
struct IRelayApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(model)
        } label: {
            Image(systemName: model.state == .connected ? "icloud.fill" : "icloud.slash")
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        GlassGroup {
            VStack(alignment: .leading, spacing: 10) {
                statusCard
                linkCard
                if let message = model.message {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glassCard()
                }
                actionsCard
                footer
            }
            .padding(12)
        }
        .frame(width: 320)
        .roundedWindow(radius: 18)
    }

    // MARK: - Cards

    private var statusCard: some View {
        HStack(spacing: 10) {
            Image(systemName: model.state == .connected ? "icloud.fill" : "icloud.slash")
                .font(.title2)
                .foregroundStyle(statusColor)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("iRelay").font(.headline)
                Text(statusText).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Circle().fill(statusColor).frame(width: 8, height: 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }

    @ViewBuilder private var linkCard: some View {
        if let pairing = model.pairing, let expires = model.pairingExpires, expires > Date() {
            VStack(alignment: .leading, spacing: 8) {
                Text("Type this code on Claude's linking page").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text(pairing.display)
                        .font(.system(size: 28, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button { model.copyPairingCode() } label: { Label("Copy", systemImage: "doc.on.doc") }
                        .glassButton()
                }
                Text("Works once, until \(expires.formatted(date: .omitted, time: .shortened)).")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Button { Task { await model.getPairingCode() } } label: {
                    Label("Link Claude…", systemImage: "link").frame(maxWidth: .infinity)
                }
                .glassButton(prominent: true)
                .controlSize(.large)
                .disabled(model.busy)
                Text("In Claude: Settings → Connectors → Add custom connector, paste \(model.serverURL.absoluteString)/mcp, then use the code from here.")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .glassCard()
        }
    }

    private var actionsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button { AppFoldersWindow.show(model: model) } label: {
                    Label("App folders…", systemImage: "folder.badge.gearshape").frame(maxWidth: .infinity)
                }
                .glassButton()
                Button { model.openICloudDrive() } label: {
                    Label("iCloud Drive", systemImage: "icloud").frame(maxWidth: .infinity)
                }
                .glassButton()
            }
            Toggle("Open at login", isOn: Binding(get: { model.startsAtLogin }, set: { model.setStartsAtLogin($0) }))
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .glassCard()
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button(role: .destructive) { confirmUnlink() } label: {
                Label("Unlink…", systemImage: "link.badge.minus")
            }
            .glassButton()
            .disabled(model.busy)
            Spacer(minLength: 0)
            Text("v\(AppModel.version)").font(.caption2).foregroundStyle(.tertiary)
            Button { NSApplication.shared.terminate(nil) } label: { Label("Quit", systemImage: "power") }
                .glassButton()
                .keyboardShortcut("q")
        }
        .controlSize(.small)
    }

    // MARK: - Status

    private var statusText: String {
        switch model.state {
        case .connected: return "Connected: Claude can reach iCloud Drive"
        case .connecting: return "Connecting…"
        case .stopped: return "Starting…"
        case .offline(let reason): return "Offline: \(reason). Retrying."
        case .needsUpdate: return "Update needed: download the new version"
        case .unlinked: return "Not linked"
        }
    }

    private var statusColor: Color {
        switch model.state {
        case .connected: return .green
        case .connecting, .stopped: return .yellow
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
        if alert.runModal() == .alertFirstButtonReturn {
            Task { await model.unlink() }
        }
    }
}
