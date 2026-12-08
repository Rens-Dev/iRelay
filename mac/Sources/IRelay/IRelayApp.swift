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
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle().fill(statusColor).frame(width: 9, height: 9)
                Text(statusText).font(.headline)
            }

            Divider()

            if let pairing = model.pairing, let expires = model.pairingExpires, expires > Date() {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Type this code on Claude's linking page:").font(.callout)
                    Text(pairing.display)
                        .font(.system(size: 28, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                    HStack {
                        Button("Copy") { model.copyPairingCode() }
                        Text("Works once, until \(expires.formatted(date: .omitted, time: .shortened)).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Button("Link Claude…") { Task { await model.getPairingCode() } }
                    .disabled(model.busy)
                Text("In Claude: Settings → Connectors → Add custom connector, paste \(model.serverURL.absoluteString)/mcp, then use the code from here.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            if let message = model.message {
                Text(message).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Toggle("Open at login", isOn: Binding(get: { model.startsAtLogin }, set: { model.setStartsAtLogin($0) }))
            Button("Choose app folders…") { AppFoldersWindow.show(model: model) }
            Button("Open iCloud Drive") { model.openICloudDrive() }
            Button("Unlink this Mac from Claude…", role: .destructive) { confirmUnlink() }
                .disabled(model.busy)
            Button("Quit iRelay") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
            Text("Version \(AppModel.version)").font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(width: 300)
    }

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
