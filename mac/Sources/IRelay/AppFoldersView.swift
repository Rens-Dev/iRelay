import AppKit
import RelayCore
import SwiftUI

/// What the app-folder window shows. A class rather than @State: @State is a macro in newer SDKs,
/// and macro plugins ship only with Xcode, not with the Command Line Tools.
@MainActor
final class AppFoldersStore: ObservableObject {
    @Published var containers: [PathGuard.AppContainer] = []
    @Published var choices: [String: Bool] = AppFolderChoices.load()
    @Published var filter = ""

    func reload() {
        containers = PathGuard.appContainersForCurrentUser(appName: AppNames.lookup)
        choices = AppFolderChoices.load()
    }
}

/// The list where each user picks which apps' iCloud folders Claude can see.
struct AppFoldersView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var store: AppFoldersStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("App folders Claude can see").font(.headline)
            Text("Apps that keep documents for you are on by default, as in Finder. The others hold app data such as settings, messages or game saves: turn one on only if you want Claude to see it.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Filter", text: $store.filter).textFieldStyle(.roundedBorder)
            List(shown, id: \.id) { container in
                Toggle(isOn: binding(for: container)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(container.name)
                        Text(container.hasDocuments ? "Documents · \(container.id)" : "App data · \(container.id)")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Text("\(onCount) of \(store.containers.count) on").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Reset to Finder's choice") {
                    store.choices = [:]
                    AppFolderChoices.save([:])
                    model.appFoldersChanged()
                }
            }
        }
        .padding(16)
        .frame(minWidth: 420, minHeight: 480)
        .onAppear { store.reload() }
    }

    private var shown: [PathGuard.AppContainer] {
        let sorted = store.containers.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let filter = store.filter
        guard !filter.isEmpty else { return sorted }
        return sorted.filter { $0.name.localizedCaseInsensitiveContains(filter) || $0.id.localizedCaseInsensitiveContains(filter) }
    }

    private var onCount: Int {
        store.containers.filter { store.choices[$0.id] ?? $0.hasDocuments }.count
    }

    private func binding(for container: PathGuard.AppContainer) -> Binding<Bool> {
        Binding(
            get: { store.choices[container.id] ?? container.hasDocuments },
            set: { on in
                // Store only differences from Finder's choice, so new apps follow the default.
                store.choices[container.id] = on == container.hasDocuments ? nil : on
                AppFolderChoices.save(store.choices)
                model.appFoldersChanged()
            }
        )
    }
}

/// A plain window for AppFoldersView (a menu-bar app has no window of its own).
@MainActor
enum AppFoldersWindow {
    private static var window: NSWindow?
    private static let store = AppFoldersStore()

    static func show(model: AppModel) {
        if window == nil {
            let controller = NSHostingController(rootView: AppFoldersView(store: store).environmentObject(model))
            let newWindow = NSWindow(contentViewController: controller)
            newWindow.title = "iRelay · App folders"
            newWindow.setContentSize(NSSize(width: 460, height: 560))
            newWindow.isReleasedWhenClosed = false
            window = newWindow
        }
        store.reload()
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
