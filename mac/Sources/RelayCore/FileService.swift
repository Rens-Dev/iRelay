import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Carries out the operations the server forwards. Every path goes through PathGuard first.
/// Results are plain JSON-compatible dictionaries matching server/src/protocol.ts.
public final class FileService {
    private let fm = FileManager.default
    private let makeGuard: (() -> PathGuard)?
    private var cachedGuard: PathGuard
    private var cachedAt = Date()
    private let guardLock = NSLock()

    /// How long a read waits for a file that is only in iCloud to download.
    public var downloadTimeout: TimeInterval = 75

    /// Where files may be read and written. Rebuilt at most once a minute, so app folders
    /// that appear after launch (a newly installed app) show up without a restart.
    public var pathGuard: PathGuard {
        guardLock.lock()
        defer { guardLock.unlock() }
        if let makeGuard, Date().timeIntervalSince(cachedAt) > 60 {
            cachedGuard = makeGuard()
            cachedAt = Date()
        }
        return cachedGuard
    }

    /// Rebuild the folder list on the next request, e.g. after the user changed which app folders to show.
    public func refresh() {
        guardLock.lock()
        cachedAt = .distantPast
        guardLock.unlock()
    }

    /// A fixed set of folders (tests).
    public init(pathGuard: PathGuard) {
        self.makeGuard = nil
        self.cachedGuard = pathGuard
    }

    /// Folders worked out again now and then (the app).
    public init(makeGuard: @escaping () -> PathGuard) {
        self.makeGuard = makeGuard
        self.cachedGuard = makeGuard()
    }

    static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Image formats Claude takes as-is; others (HEIC, TIFF…) are converted to JPEG.
    static let passThroughImages: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]
    /// Formats macOS's `textutil` turns into plain text.
    static let textutilExtensions: Set<String> = ["doc", "docx", "rtf", "rtfd", "odt", "wordml", "webarchive"]

    // MARK: - Dispatch

    public func handle(op: String, args: [String: Any]) throws -> Any {
        do {
            switch op {
            case "list":
                return try list(path: string(args, "path"), limit: int(args, "limit", 100), offset: int(args, "offset", 0))
            case "search":
                return try search(query: string(args, "query"), kind: string(args, "kind"),
                                  path: string(args, "path"), limit: int(args, "limit", 25))
            case "stat":
                let path = try pathGuard.normalised(string(args, "path"))
                return entry(try existingURL(path), path)
            case "read":
                return try read(path: string(args, "path"), maxBytes: int(args, "maxBytes", 1_000_000))
            case "write":
                return try write(path: string(args, "path"), content: string(args, "content"),
                                 ifModified: args["ifModified"] as? String, createOnly: (args["createOnly"] as? Bool) ?? false)
            case "mkdir":
                return try mkdir(path: string(args, "path"))
            case "move":
                return try move(from: string(args, "from"), to: string(args, "to"))
            case "trash":
                return try trash(path: string(args, "path"))
            default:
                throw RelayError("bad_request", "Unknown operation \"\(op)\"; update the Mac app")
            }
        } catch {
            throw Self.relayError(error)
        }
    }

    // MARK: - Operations

    func list(path: String, limit: Int, offset: Int) throws -> [String: Any] {
        let logical = try pathGuard.normalised(path)
        let dir = try existingURL(logical)
        guard isFolder(dir) else { throw RelayError("not_a_folder", "\"\(logical)\" is a file") }
        let names = try fm.contentsOfDirectory(atPath: dir.resolvingSymlinksInPath().path)
        var seen = Set<String>()
        var entries: [[String: Any]] = []
        for name in names {
            var shown = name
            if name.hasPrefix(".") {
                // Show ".Report.pdf.icloud" placeholders as "Report.pdf"; hide other hidden files.
                guard name.hasSuffix(".icloud"), name.count > 8 else { continue }
                shown = String(name.dropFirst().dropLast(7))
            }
            guard seen.insert(shown).inserted else { continue }
            let childLogical = logical.isEmpty ? shown : "\(logical)/\(shown)"
            entries.append(entry(dir.appendingPathComponent(shown), childLogical))
        }
        if logical.isEmpty {
            // Apps' own iCloud folders (Obsidian, Pages…) sit at the top, as in Finder.
            for app in pathGuard.appFolders where seen.insert(app.name).inserted {
                entries.append(entry(app.url, app.name))
            }
        }
        entries.sort { a, b in
            let af = (a["kind"] as? String) == "folder", bf = (b["kind"] as? String) == "folder"
            if af != bf { return af }
            return ((a["name"] as? String) ?? "").localizedStandardCompare((b["name"] as? String) ?? "") == .orderedAscending
        }
        let start = min(max(offset, 0), entries.count)
        let end = min(start + max(limit, 1), entries.count)
        return ["entries": Array(entries[start..<end]), "total": entries.count]
    }

    func search(query: String, kind: String, path: String, limit: Int) throws -> [String: Any] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw RelayError("bad_request", "Search words are needed") }
        let logical = try pathGuard.normalised(path)
        let scopes: [URL]
        if logical.isEmpty {
            scopes = pathGuard.allowedRealRoots
        } else {
            let dir = try existingURL(logical)
            guard isFolder(dir) else { throw RelayError("not_a_folder", "\"\(logical)\" is a file") }
            scopes = [dir.resolvingSymlinksInPath()]
        }
        var results: [[String: Any]] = []
        var seen = Set<String>()
        var truncated = false
        outer: for scope in scopes {
            let args = kind == "content" ? ["-onlyin", scope.path, trimmed] : ["-onlyin", scope.path, "-name", trimmed]
            for line in try run("/usr/bin/mdfind", args, timeout: 20).split(separator: "\n") {
                let real = URL(fileURLWithPath: String(line))
                guard let logicalHit = pathGuard.logicalPath(forReal: real), !logicalHit.isEmpty,
                      !logicalHit.split(separator: "/").contains(where: { $0.hasPrefix(".") }),
                      seen.insert(logicalHit).inserted else { continue }
                if results.count == limit { truncated = true; break outer }
                results.append(entry(real, logicalHit))
            }
        }
        return ["results": results, "truncated": truncated]
    }

    func read(path: String, maxBytes: Int) throws -> [String: Any] {
        let logical = try pathGuard.normalised(path)
        let url = try existingURL(logical)
        guard !isFolder(url) else { throw RelayError("is_a_folder", "\"\(logical)\" is a folder; use list_folder") }
        try ensureDownloaded(url)
        let info = entry(url, logical)
        let size = (info["size"] as? Int) ?? 0
        let ext = url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)

        func result(_ mime: String, _ encoding: String, _ data: String, truncated: Bool = false) -> [String: Any] {
            ["entry": info, "mimeType": mime, "encoding": encoding, "data": data, "truncated": truncated]
        }

        if let type, type.conforms(to: .image) {
            guard size <= maxBytes else { throw RelayError("too_large", "Image is \(size) bytes; the limit is \(maxBytes)") }
            var data = try coordinatedRead(url) { try Data(contentsOf: $0) }
            var mime = type.preferredMIMEType ?? "application/octet-stream"
            if !Self.passThroughImages.contains(mime) {
                guard let jpeg = Self.jpeg(from: data) else {
                    throw RelayError("unsupported_type", "Could not convert this image to JPEG")
                }
                data = jpeg
                mime = "image/jpeg"
            }
            return result(mime, "base64", data.base64EncodedString())
        }
        if let type, type.conforms(to: .pdf) {
            guard size <= maxBytes else { throw RelayError("too_large", "PDF is \(size) bytes; the limit is \(maxBytes)") }
            let data = try coordinatedRead(url) { try Data(contentsOf: $0) }
            return result("application/pdf", "base64", data.base64EncodedString())
        }
        if Self.textutilExtensions.contains(ext) {
            let text = try coordinatedRead(url) { try run("/usr/bin/textutil", ["-convert", "txt", "-stdout", $0.path], timeout: 30) }
            let (cut, truncated) = Self.prefix(Data(text.utf8), maxBytes)
            return result("text/plain", "utf8", cut, truncated: truncated)
        }
        // Everything else: text if it looks like text.
        let head = try coordinatedRead(url) { u -> Data in
            let handle = try FileHandle(forReadingFrom: u)
            defer { try? handle.close() }
            return try handle.read(upToCount: maxBytes + 1) ?? Data()
        }
        let declaredText = type.map { t in [UTType.text, .sourceCode, .json, .xml, .yaml, .commaSeparatedText].contains { t.conforms(to: $0) } } ?? false
        guard declaredText || Self.looksLikeText(head) else {
            throw RelayError("unsupported_type", "Can't read .\(ext) files yet: text, images, PDFs and Word/RTF documents only")
        }
        let (cut, truncated) = Self.prefix(head, maxBytes)
        let mime = type?.preferredMIMEType ?? "text/plain"
        return result(mime.hasPrefix("text/") || mime.contains("json") || mime.contains("xml") ? mime : "text/plain", "utf8", cut, truncated: truncated)
    }

    func write(path: String, content: String, ifModified: String?, createOnly: Bool) throws -> [String: Any] {
        let logical = try pathGuard.normalised(path)
        let url = try pathGuard.forCreating(logical)
        let exists = fm.fileExists(atPath: url.path) || fm.fileExists(atPath: PathGuard.placeholderURL(for: url).path)
        if exists {
            if createOnly { throw RelayError("already_exists", "\"\(logical)\" already exists") }
            if isFolder(url) { throw RelayError("is_a_folder", "\"\(logical)\" is a folder") }
            if let expected = ifModified {
                try ensureDownloaded(url)
                let current = (entry(url, logical)["modified"] as? String) ?? ""
                if !Self.sameInstant(current, expected) {
                    throw RelayError("conflict", "\"\(logical)\" was modified at \(current), not \(expected)")
                }
            }
        }
        let data = Data(content.utf8)
        try coordinatedWrite(url, options: exists ? .forReplacing : []) { try data.write(to: $0, options: .atomic) }
        return entry(url, logical)
    }

    func mkdir(path: String) throws -> [String: Any] {
        let logical = try pathGuard.normalised(path)
        let url = try pathGuard.forCreatingFolders(logical)
        if fm.fileExists(atPath: url.path) {
            guard isFolder(url) else { throw RelayError("already_exists", "A file named \"\(logical)\" already exists") }
            return entry(url, logical)
        }
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return entry(url, logical)
    }

    func move(from: String, to: String) throws -> [String: Any] {
        let source = try pathGuard.normalised(from)
        let destination = try pathGuard.normalised(to)
        try refuseProtected(source)
        let src = try existingURL(source)
        let dst = try pathGuard.forCreating(destination)
        if fm.fileExists(atPath: dst.path) || fm.fileExists(atPath: PathGuard.placeholderURL(for: dst).path) {
            throw RelayError("already_exists", "\"\(destination)\" already exists")
        }
        if destination.hasPrefix(source + "/") {
            throw RelayError("bad_request", "Can't move a folder into itself")
        }
        var coordError: NSError?
        var failure: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: src, options: .forMoving, writingItemAt: dst, options: .forReplacing,
                               error: &coordError) { s, d in
            do {
                try self.fm.moveItem(at: s, to: d)
                coordinator.item(at: s, didMoveTo: d)
            } catch { failure = error }
        }
        if let coordError { throw coordError }
        if let failure { throw failure }
        return entry(dst, destination)
    }

    func trash(path: String) throws -> [String: Any] {
        let logical = try pathGuard.normalised(path)
        try refuseProtected(logical)
        var url = try existingURL(logical)
        if !fm.fileExists(atPath: url.path) { url = PathGuard.placeholderURL(for: url) }
        try coordinatedWrite(url, options: .forDeleting) { try self.fm.trashItem(at: $0, resultingItemURL: nil) }
        return ["path": logical]
    }

    // MARK: - Entries and downloads

    func existingURL(_ logical: String) throws -> URL {
        logical.isEmpty ? pathGuard.root : try pathGuard.existing(logical)
    }

    func isFolder(_ url: URL) -> Bool {
        var dir: ObjCBool = false
        return fm.fileExists(atPath: url.resolvingSymlinksInPath().path, isDirectory: &dir) && dir.boolValue
    }

    /// The JSON the server expects for one item (see `Entry` in protocol.ts).
    public func entry(_ url: URL, _ logical: String) -> [String: Any] {
        let fresh = URL(fileURLWithPath: url.path) // resource values are cached per URL instance
        let realExists = fm.fileExists(atPath: fresh.path)
        let target = realExists ? fresh.resolvingSymlinksInPath() : PathGuard.placeholderURL(for: fresh)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
                                          .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        let values = try? target.resourceValues(forKeys: keys)
        let folder = realExists && (values?.isDirectory ?? false)
        var downloaded = realExists
        if realExists, !folder, values?.isUbiquitousItem == true, let status = values?.ubiquitousItemDownloadingStatus {
            downloaded = status != .notDownloaded
        }
        var result: [String: Any] = [
            "name": logical.split(separator: "/").last.map(String.init) ?? "iCloud Drive",
            "path": logical,
            "kind": folder ? "folder" : "file",
            "modified": Self.iso.string(from: values?.contentModificationDate ?? Date(timeIntervalSince1970: 0)),
            "downloaded": downloaded,
        ]
        if !folder, realExists, let size = values?.fileSize { result["size"] = size }
        return result
    }

    func isDownloaded(_ url: URL) -> Bool {
        let fresh = URL(fileURLWithPath: url.path)
        if !fm.fileExists(atPath: fresh.path) { return false } // only a ".icloud" placeholder
        let values = try? fresh.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        guard values?.isUbiquitousItem == true, let status = values?.ubiquitousItemDownloadingStatus else { return true }
        return status != .notDownloaded
    }

    /// Ask iCloud for a file that is only in the cloud, and wait until it is on the Mac.
    func ensureDownloaded(_ url: URL) throws {
        if isDownloaded(url) { return }
        try fm.startDownloadingUbiquitousItem(at: url)
        let deadline = Date().addingTimeInterval(downloadTimeout)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.5)
            if isDownloaded(url) { return }
        }
        throw RelayError("download_timeout", "Still downloading from iCloud after \(Int(downloadTimeout)) s")
    }

    func refuseProtected(_ logical: String) throws {
        if logical.isEmpty { throw RelayError("permission_denied", "The top of iCloud Drive can't be moved or trashed") }
        if !logical.contains("/"), pathGuard.appFolder(named: logical) != nil {
            throw RelayError("permission_denied", "\"\(logical)\" is an app's iCloud folder; it can't be moved or trashed")
        }
        if (logical == "Desktop" || logical == "Documents"),
           (try? fm.destinationOfSymbolicLink(atPath: pathGuard.root.appendingPathComponent(logical).path)) != nil {
            throw RelayError("permission_denied", "The synced \(logical) folder can't be moved or trashed")
        }
    }

    // MARK: - Coordination, processes, errors

    func coordinatedRead<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        var coordError: NSError?
        var outcome: Result<T, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordError) { u in
            outcome = Result { try body(u) }
        }
        if let coordError { throw coordError }
        guard let finished = outcome else { throw RelayError("internal", "File coordination did not run") }
        return try finished.get()
    }

    func coordinatedWrite(_ url: URL, options: NSFileCoordinator.WritingOptions, _ body: (URL) throws -> Void) throws {
        var coordError: NSError?
        var failure: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: options, error: &coordError) { u in
            do { try body(u) } catch { failure = error }
        }
        if let coordError { throw coordError }
        if let failure { throw failure }
    }

    /// Run a command-line tool (no shell) and return what it printed.
    func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw RelayError("internal", "\((tool as NSString).lastPathComponent) failed")
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func relayError(_ error: Error) -> RelayError {
        if let relay = error as? RelayError { return relay }
        if let cocoa = error as? CocoaError {
            switch cocoa.code {
            case .fileNoSuchFile, .fileReadNoSuchFile:
                return RelayError("not_found", "The file no longer exists")
            case .fileWriteFileExists:
                return RelayError("already_exists", "Something already exists there")
            case .fileReadNoPermission, .fileWriteNoPermission:
                return RelayError("permission_denied", "macOS denied access. Allow iRelay in System Settings → Privacy & Security → Files and Folders")
            case .fileWriteOutOfSpace:
                return RelayError("internal", "The Mac is out of disk space")
            default: break
            }
        }
        return RelayError("internal", (error as NSError).localizedDescription)
    }

    // MARK: - Small helpers

    func string(_ args: [String: Any], _ key: String) throws -> String {
        if let value = args[key] as? String { return value }
        if args[key] == nil, key == "path" { return "" }
        throw RelayError("bad_request", "Missing \"\(key)\"")
    }

    func int(_ args: [String: Any], _ key: String, _ fallback: Int) -> Int {
        (args[key] as? NSNumber)?.intValue ?? fallback
    }

    /// The first `max` bytes as text, without splitting a UTF-8 character.
    static func prefix(_ data: Data, _ max: Int) -> (String, Bool) {
        guard data.count > max else { return (String(decoding: data, as: UTF8.self), false) }
        var end = max
        // Step back over continuation bytes (10xxxxxx) so the cut lands on a character boundary.
        while end > 0, data[data.startIndex + end] & 0xC0 == 0x80 { end -= 1 }
        return (String(decoding: data.prefix(end), as: UTF8.self), true)
    }

    /// No NUL bytes and valid UTF-8 (allowing a character cut at the end) in the first 8 KB.
    static func looksLikeText(_ data: Data) -> Bool {
        let sample = data.prefix(8192)
        if sample.contains(0) { return false }
        for trim in 0...3 where sample.count >= trim {
            if String(data: sample.dropLast(trim), encoding: .utf8) != nil { return true }
        }
        return false
    }

    static func sameInstant(_ a: String, _ b: String) -> Bool {
        // Accept any ISO 8601 spelling of the same second, with or without fractions or offsets.
        let withFractions = ISO8601DateFormatter()
        withFractions.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func parse(_ s: String) -> Date? { iso.date(from: s) ?? withFractions.date(from: s) }
        guard let da = parse(a), let db = parse(b) else { return a == b }
        return Int(da.timeIntervalSince1970) == Int(db.timeIntervalSince1970)
    }

    static func jpeg(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }
}
