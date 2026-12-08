import Foundation

/// An error the Mac sends back to the server. `code` must match ErrorCode in server/src/protocol.ts.
public struct RelayError: Error, Equatable {
    public let code: String
    public let message: String
    public init(_ code: String, _ message: String) {
        self.code = code
        self.message = message
    }
}

/// Turns the paths Claude sends ("Documents/Notes/todo.md") into file URLs, and refuses anything
/// that would land outside iCloud Drive, whether through "..", odd characters or a symlink.
public struct PathGuard {
    /// An app's own iCloud folder (Obsidian, Pages…), shown at the top of iCloud Drive like Finder does.
    public struct AppFolder: Equatable {
        /// Top-level name Claude sees, e.g. "Obsidian".
        public let name: String
        /// The folder served: the container's "Documents" when it has one, else the container itself.
        public let url: URL
        /// The container's ID, e.g. "iCloud~md~obsidian".
        public let containerID: String
    }

    /// iCloud Drive as the Finder shows it: ~/Library/Mobile Documents/com~apple~CloudDocs.
    public let root: URL
    /// App folders from ~/Library/Mobile Documents, each under its own top-level name.
    public let appFolders: [AppFolder]
    /// Real (symlink-resolved) folders a path may end up in: iCloud Drive itself, Desktop and
    /// Documents when "Desktop & Documents Folders" sync is on (they appear in iCloud Drive as
    /// links), and every app folder.
    public let allowedRealRoots: [URL]

    /// One app's iCloud container in ~/Library/Mobile Documents, before deciding whether to serve it.
    public struct AppContainer: Equatable {
        /// e.g. "iCloud~md~obsidian".
        public let id: String
        /// The app's name, e.g. "Obsidian" (not yet made unique).
        public let name: String
        /// Has a "Documents" folder with something in it: an app that keeps documents for the
        /// user, which Finder shows in iCloud Drive. Containers without one hold app data.
        public let hasDocuments: Bool
        /// The folder that would be served: "Documents" when present, else the container itself.
        public let url: URL
    }

    /// - Parameters:
    ///   - appContainers: ~/Library/Mobile Documents, to also serve apps' iCloud folders; nil for none.
    ///   - appName: display name for a container ID such as "iCloud~md~obsidian", or nil to derive one.
    ///   - include: which app containers to serve. By default, those Finder would show.
    public init(root: URL, home: URL, appContainers: URL? = nil,
                appName: (String) -> String? = { _ in nil },
                include: (AppContainer) -> Bool = { $0.hasDocuments }) {
        let drive = root.standardizedFileURL
        self.root = drive
        var roots = [drive.resolvingSymlinksInPath()]
        let fm = FileManager.default
        for name in ["Desktop", "Documents"] {
            let link = drive.appendingPathComponent(name)
            // Only when iCloud Drive holds the link Apple creates for Desktop & Documents sync.
            if (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil {
                roots.append(home.appendingPathComponent(name).resolvingSymlinksInPath())
            }
        }
        var folders: [AppFolder] = []
        if let appContainers {
            let chosen = Self.appContainers(in: appContainers, appName: appName).filter(include)
            folders = Self.uniquelyNamed(chosen, iCloudDrive: drive)
        }
        self.appFolders = folders
        self.allowedRealRoots = roots + folders.map { $0.url.resolvingSymlinksInPath() }
    }

    static var mobileDocuments: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents", isDirectory: true)
    }

    /// The default location on this Mac.
    public static func forCurrentUser(appName: (String) -> String? = { _ in nil },
                                      include: (AppContainer) -> Bool = { $0.hasDocuments }) -> PathGuard {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let root = mobileDocuments.appendingPathComponent("com~apple~CloudDocs", isDirectory: true)
        return PathGuard(root: root, home: home, appContainers: mobileDocuments, appName: appName, include: include)
    }

    /// Every app container on this Mac, for the Mac app's "App folders" list.
    public static func appContainersForCurrentUser(appName: (String) -> String?) -> [AppContainer] {
        appContainers(in: mobileDocuments, appName: appName)
    }

    /// Every app container except iCloud Drive itself, sorted by ID so names stay stable.
    public static func appContainers(in containers: URL, appName: (String) -> String?) -> [AppContainer] {
        let fm = FileManager.default
        let ids = ((try? fm.contentsOfDirectory(atPath: containers.path)) ?? [])
            .filter { !$0.hasPrefix(".") && $0 != "com~apple~CloudDocs" }
            .sorted()
        var result: [AppContainer] = []
        for id in ids {
            let container = containers.appendingPathComponent(id, isDirectory: true)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: container.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let documents = container.appendingPathComponent("Documents", isDirectory: true)
            let visible = ((try? fm.contentsOfDirectory(atPath: documents.path)) ?? []).filter { !$0.hasPrefix(".") }
            let hasDocuments = !visible.isEmpty
            let served = fm.fileExists(atPath: documents.path) ? documents : container
            result.append(AppContainer(id: id, name: cleanName(appName(id) ?? fallbackName(id)),
                                       hasDocuments: hasDocuments, url: served))
        }
        return result
    }

    /// Top-level names that clash with something in iCloud Drive, or with each other, get
    /// " (app)", " (app 2)"…
    static func uniquelyNamed(_ containers: [AppContainer], iCloudDrive: URL) -> [AppFolder] {
        var taken = Set(((try? FileManager.default.contentsOfDirectory(atPath: iCloudDrive.path)) ?? []).map { $0.lowercased() })
        var result: [AppFolder] = []
        for container in containers {
            var name = container.name
            var n = 1
            while taken.contains(name.lowercased()) {
                name = n == 1 ? "\(container.name) (app)" : "\(container.name) (app \(n))"
                n += 1
            }
            taken.insert(name.lowercased())
            result.append(AppFolder(name: name, url: container.url, containerID: container.id))
        }
        return result
    }

    /// "iCloud~md~obsidian" → "Obsidian", "com~apple~Pages" → "Pages".
    static func fallbackName(_ containerID: String) -> String {
        let last = containerID.split(separator: "~").last.map(String.init) ?? containerID
        return last.prefix(1).uppercased() + last.dropFirst()
    }

    /// A display name is used as a path component: no "/" and no leading dot.
    static func cleanName(_ name: String) -> String {
        var cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\0", with: "")
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        return cleaned.isEmpty ? "App" : cleaned
    }

    /// The app folder a top-level name refers to, if any.
    public func appFolder(named name: String) -> AppFolder? {
        appFolders.first { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }
    }

    /// Split and check a path. "" and "/" mean the top of iCloud Drive.
    public func components(_ path: String) throws -> [String] {
        if path.utf8.count > 1024 { throw RelayError("bad_request", "Path is too long") }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        for part in parts {
            if part == "." || part == ".." {
                throw RelayError("outside_icloud", "Paths may not contain \".\" or \"..\"")
            }
            if part.contains("\0") {
                throw RelayError("bad_request", "Path contains characters that are not allowed")
            }
            if part.utf8.count > 255 { throw RelayError("bad_request", "A name in the path is too long") }
        }
        return parts
    }

    /// The logical path in the form the server uses, without leading or trailing slashes.
    public func normalised(_ path: String) throws -> String {
        try components(path).joined(separator: "/")
    }

    /// URL of an item that must already exist.
    public func existing(_ path: String) throws -> URL {
        let url = try unresolvedURL(path)
        guard FileManager.default.fileExists(atPath: url.path) || isEvictedPlaceholder(url) else {
            let shown = try normalised(path)
            throw RelayError("not_found", "Nothing at \"\(shown)\"")
        }
        try ensureInside(url.resolvingSymlinksInPath())
        return url
    }

    /// URL for an item about to be created: its parent must exist and lie inside iCloud Drive,
    /// and the item itself must not be a symlink that points elsewhere.
    public func forCreating(_ path: String) throws -> URL {
        let parts = try components(path)
        guard !parts.isEmpty else { throw RelayError("bad_request", "A file name is needed") }
        let url = try unresolvedURL(path)
        let parent = url.deletingLastPathComponent()
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isFolder) else {
            throw RelayError("not_found", "The folder \"\(parts.dropLast().joined(separator: "/"))\" does not exist; create it first")
        }
        guard isFolder.boolValue else { throw RelayError("not_a_folder", "\"\(parts.dropLast().joined(separator: "/"))\" is a file") }
        try ensureInside(parent.resolvingSymlinksInPath())
        if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) {
            let resolved = URL(fileURLWithPath: target, relativeTo: parent).standardizedFileURL.resolvingSymlinksInPath()
            try ensureInside(resolved)
        }
        return url
    }

    /// For creating nested folders: the deepest folder that already exists must be inside.
    public func forCreatingFolders(_ path: String) throws -> URL {
        let parts = try components(path)
        guard !parts.isEmpty else { throw RelayError("bad_request", "A folder name is needed") }
        let url = try unresolvedURL(path)
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path) {
            probe.deleteLastPathComponent()
        }
        try ensureInside(probe.resolvingSymlinksInPath())
        return url
    }

    /// Map a real file URL (for example from Spotlight) back to a logical path, or nil if outside.
    public func logicalPath(forReal url: URL) -> String? {
        let real = url.resolvingSymlinksInPath().path
        let rootReal = allowedRealRoots[0].path
        if let rel = relative(real, to: rootReal) { return rel }
        for app in appFolders {
            if let rel = relative(real, to: app.url.resolvingSymlinksInPath().path) {
                return rel.isEmpty ? app.name : "\(app.name)/\(rel)"
            }
        }
        let appRoots = Set(appFolders.map { $0.url.resolvingSymlinksInPath().path })
        for extra in allowedRealRoots.dropFirst() where !appRoots.contains(extra.path) {
            if let rel = relative(real, to: extra.path) {
                let name = extra.lastPathComponent // "Desktop" or "Documents"
                return rel.isEmpty ? name : "\(name)/\(rel)"
            }
        }
        return nil
    }

    // MARK: - Helpers

    func unresolvedURL(_ path: String) throws -> URL {
        var parts = try components(path)
        var url = root
        // "Obsidian/Vault/note.md" lives in Obsidian's own container, not in iCloud Drive's folder.
        if let first = parts.first, let app = appFolder(named: first) {
            url = app.url
            parts.removeFirst()
        }
        for part in parts { url.appendPathComponent(part) }
        return url
    }

    func ensureInside(_ realURL: URL) throws {
        let p = realURL.standardizedFileURL.path
        for allowed in allowedRealRoots where relative(p, to: allowed.path) != nil { return }
        throw RelayError("outside_icloud", "That path leads outside iCloud Drive")
    }

    /// Older macOS keeps files that are only in iCloud as ".Name.icloud" placeholders.
    func isEvictedPlaceholder(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: Self.placeholderURL(for: url).path)
    }

    public static func placeholderURL(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
    }

    /// "a/b/c" relative to "a" is "b/c"; "a" relative to "a" is ""; "ab" relative to "a" is nil.
    func relative(_ path: String, to base: String) -> String? {
        let base = base.hasSuffix("/") ? String(base.dropLast()) : base
        if path == base { return "" }
        guard path.hasPrefix(base + "/") else { return nil }
        return String(path.dropFirst(base.count + 1))
    }
}
