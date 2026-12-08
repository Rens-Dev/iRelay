import Foundation
import Testing
@testable import RelayCore

/// Each test gets a fresh fake home with an iCloud Drive folder, synced Desktop/Documents
/// links, and a sneaky link that points outside.
@Suite(.serialized)
final class RelayCoreTests {
    let home: URL
    let service: FileService
    var guardian: PathGuard { service.pathGuard }

    init() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("relay-test-\(UUID().uuidString)").resolvingSymlinksInPath()
        let drive = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        try fm.createDirectory(at: drive.appendingPathComponent("Projects"), withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent("Documents/School"), withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent("Desktop"), withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent("Secrets"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: drive.appendingPathComponent("Documents"), withDestinationURL: home.appendingPathComponent("Documents"))
        try fm.createSymbolicLink(at: drive.appendingPathComponent("Desktop"), withDestinationURL: home.appendingPathComponent("Desktop"))
        try fm.createSymbolicLink(at: drive.appendingPathComponent("Projects/escape"), withDestinationURL: home.appendingPathComponent("Secrets"))
        try "hello".write(to: drive.appendingPathComponent("Projects/a.md"), atomically: true, encoding: .utf8)
        try "top secret".write(to: home.appendingPathComponent("Secrets/key.txt"), atomically: true, encoding: .utf8)
        try "essay".write(to: home.appendingPathComponent("Documents/School/essay.txt"), atomically: true, encoding: .utf8)
        try Data([0, 1, 2, 3, 0xFF]).write(to: drive.appendingPathComponent("Projects/blob.bin"))
        self.home = home
        self.service = FileService(pathGuard: PathGuard(root: drive, home: home))
    }

    deinit {
        try? FileManager.default.removeItem(at: home)
    }

    private func call(_ op: String, _ args: [String: Any]) throws -> [String: Any] {
        try service.handle(op: op, args: args) as! [String: Any]
    }

    private func code(_ op: String, _ args: [String: Any]) -> String? {
        do { _ = try service.handle(op: op, args: args); return nil } catch { return (error as? RelayError)?.code }
    }

    // MARK: - Path safety

    @Test func testRejectsDotDot() {
        #expect(code("read", ["path": "Projects/../../../Secrets/key.txt", "maxBytes": 1000]) == "outside_icloud")
        #expect(code("list", ["path": "..", "limit": 10, "offset": 0]) == "outside_icloud")
    }

    @Test func testRejectsSymlinkEscape() {
        #expect(code("read", ["path": "Projects/escape/key.txt", "maxBytes": 1000]) == "outside_icloud")
        #expect(code("list", ["path": "Projects/escape", "limit": 10, "offset": 0]) == "outside_icloud")
        #expect(code("write", ["path": "Projects/escape/new.txt", "content": "x", "createOnly": false]) == "outside_icloud")
        #expect(code("mkdir", ["path": "Projects/escape/sub/deeper"]) == "outside_icloud")
    }

    @Test func testFollowsSyncedDocumentsLink() throws {
        let read = try call("read", ["path": "Documents/School/essay.txt", "maxBytes": 1000])
        #expect(read["data"] as? String == "essay")
        #expect(guardian.allowedRealRoots.count == 3)
    }

    @Test func testMapsSpotlightPathsBack() {
        #expect(guardian.logicalPath(forReal: home.appendingPathComponent("Documents/School/essay.txt")) == "Documents/School/essay.txt")
        #expect(guardian.logicalPath(forReal: guardian.root.appendingPathComponent("Projects/a.md")) == "Projects/a.md")
        #expect(guardian.logicalPath(forReal: home.appendingPathComponent("Secrets/key.txt")) == nil)
        #expect(guardian.logicalPath(forReal: home.appendingPathComponent("DocumentsX/a.txt")) == nil)
    }

    // MARK: - Operations

    @Test func testListsTopLevelFoldersFirst() throws {
        let result = try call("list", ["path": "", "limit": 100, "offset": 0])
        let names = (result["entries"] as! [[String: Any]]).map { $0["name"] as! String }
        #expect(names == ["Desktop", "Documents", "Projects"])
        let paged = try call("list", ["path": "Projects", "limit": 1, "offset": 1])
        #expect((paged["entries"] as! [[String: Any]]).count == 1)
        #expect(paged["total"] as? Int == 3) // a.md, blob.bin, escape
    }

    @Test func testRefusesBinary() {
        #expect(code("read", ["path": "Projects/blob.bin", "maxBytes": 1000]) == "unsupported_type")
    }

    @Test func testTruncatesTextOnCharacterBoundary() throws {
        try "héllo".write(to: guardian.root.appendingPathComponent("Projects/u.txt"), atomically: true, encoding: .utf8)
        let read = try call("read", ["path": "Projects/u.txt", "maxBytes": 2]) // "h" + first byte of "é"
        #expect(read["data"] as? String == "h")
        #expect(read["truncated"] as? Bool == true)
    }

    @Test func testWriteCreateOnlyAndConflict() throws {
        let created = try call("write", ["path": "Projects/new.md", "content": "v1", "createOnly": true])
        #expect(code("write", ["path": "Projects/new.md", "content": "v2", "createOnly": true]) == "already_exists")
        #expect(code("write", ["path": "Projects/new.md", "content": "v2", "createOnly": false,
                                      "ifModified": "2001-01-01T00:00:00Z"]) == "conflict")
        _ = try call("write", ["path": "Projects/new.md", "content": "v2", "createOnly": false,
                               "ifModified": created["modified"] as! String])
        let read = try call("read", ["path": "Projects/new.md", "maxBytes": 1000])
        #expect(read["data"] as? String == "v2")
        #expect(code("write", ["path": "Missing/new.md", "content": "x", "createOnly": false]) == "not_found")
    }

    @Test func testMkdirMoveTrash() throws {
        _ = try call("mkdir", ["path": "Projects/2027/Q1"])
        let moved = try call("move", ["from": "Projects/a.md", "to": "Projects/2027/Q1/a.md"])
        #expect(moved["path"] as? String == "Projects/2027/Q1/a.md")
        #expect(code("move", ["from": "Projects/blob.bin", "to": "Projects/2027/Q1/a.md"]) == "already_exists")
        #expect(code("move", ["from": "Projects/2027", "to": "Projects/2027/Q1/inside"]) == "bad_request")
        #expect(code("trash", ["path": ""]) == "permission_denied")
        #expect(code("trash", ["path": "Documents"]) == "permission_denied")
        _ = try call("trash", ["path": "Projects/2027/Q1/a.md"])
        #expect(!FileManager.default.fileExists(atPath: guardian.root.appendingPathComponent("Projects/2027/Q1/a.md").path))
    }

    // MARK: - App folders

    @Test func testServesAppFolders() throws {
        let fm = FileManager.default
        let containers = home.appendingPathComponent("Library/Mobile Documents")
        let vault = containers.appendingPathComponent("iCloud~md~obsidian/Documents/Vault")
        try fm.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        try "# Biologie".write(to: vault.appendingPathComponent("note.md"), atomically: true, encoding: .utf8)
        let pagesDocs = containers.appendingPathComponent("com~apple~Pages/Documents")
        try fm.createDirectory(at: pagesDocs, withIntermediateDirectories: true)
        try "x".write(to: pagesDocs.appendingPathComponent("Report.pages"), atomically: true, encoding: .utf8)
        // App data: no Documents folder, or an empty one. Hidden unless the user picks it.
        try fm.createDirectory(at: containers.appendingPathComponent("iCloud~com~example~settings"), withIntermediateDirectories: true)
        try "{}".write(to: containers.appendingPathComponent("iCloud~com~example~settings/data.json"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: containers.appendingPathComponent("iCloud~com~example~game/Documents"), withIntermediateDirectories: true)
        // A user folder already called "Pages" pushes the app folder to "Pages (app)".
        try fm.createDirectory(at: guardian.root.appendingPathComponent("Pages"), withIntermediateDirectories: true)
        let names: (String) -> String? = { $0 == "iCloud~md~obsidian" ? "Obsidian" : nil }

        // Finder's choice by default.
        let all = PathGuard.appContainers(in: containers, appName: names)
        #expect(all.map(\.hasDocuments) == [true, false, false, true]) // Pages, game, settings, Obsidian
        let pg = PathGuard(root: guardian.root, home: home, appContainers: containers, appName: names)
        #expect(pg.appFolders.map(\.name) == ["Pages (app)", "Obsidian"])
        let apps = FileService(pathGuard: pg)

        let top = try apps.handle(op: "list", args: ["path": "", "limit": 100, "offset": 0]) as! [String: Any]
        let topNames = (top["entries"] as! [[String: Any]]).map { $0["name"] as! String }
        #expect(topNames == ["Desktop", "Documents", "Obsidian", "Pages", "Pages (app)", "Projects"])

        // Read and write inside the vault; hidden .obsidian stays out of listings.
        let read = try apps.handle(op: "read", args: ["path": "Obsidian/Vault/note.md", "maxBytes": 1000]) as! [String: Any]
        #expect(read["data"] as? String == "# Biologie")
        let vaultList = try apps.handle(op: "list", args: ["path": "obsidian/Vault", "limit": 10, "offset": 0]) as! [String: Any]
        #expect((vaultList["entries"] as! [[String: Any]]).map { $0["name"] as! String } == ["note.md"])
        _ = try apps.handle(op: "write", args: ["path": "Obsidian/Vault/new.md", "content": "hi", "createOnly": true])
        #expect(fm.fileExists(atPath: vault.appendingPathComponent("new.md").path))
        #expect(pg.logicalPath(forReal: vault.appendingPathComponent("note.md")) == "Obsidian/Vault/note.md")

        func errorCode(_ service: FileService, _ op: String, _ args: [String: Any]) -> String? {
            do { _ = try service.handle(op: op, args: args); return nil } catch { return (error as? RelayError)?.code }
        }
        // App data stays out of reach unless picked; app folders can't be moved or trashed.
        #expect(errorCode(apps, "list", ["path": "Settings", "limit": 10, "offset": 0]) == "not_found")
        #expect(errorCode(apps, "trash", ["path": "Obsidian"]) == "permission_denied")
        #expect(errorCode(apps, "read", ["path": "Obsidian/../../com~apple~CloudDocs/Projects/a.md", "maxBytes": 1000]) == "outside_icloud")

        // The user picks the settings app's data too.
        let picked = PathGuard(root: guardian.root, home: home, appContainers: containers, appName: names,
                               include: { $0.hasDocuments || $0.id == "iCloud~com~example~settings" })
        #expect(picked.appFolders.map(\.name) == ["Pages (app)", "Settings", "Obsidian"])
        let withPick = FileService(pathGuard: picked)
        let settings = try withPick.handle(op: "list", args: ["path": "Settings", "limit": 10, "offset": 0]) as! [String: Any]
        #expect((settings["entries"] as! [[String: Any]]).map { $0["name"] as! String } == ["data.json"])
        #expect(errorCode(withPick, "move", ["from": "Settings", "to": "Projects/Settings"]) == "permission_denied")
    }

    @Test func testPairingCodeDisplay() throws {
        let json = #"{"code":"ABCDEFGH","expiresIn":600}"#.data(using: .utf8)!
        let code = try JSONDecoder().decode(ServerAPI.PairingCode.self, from: json)
        #expect(code.display == "ABCD-EFGH")
    }
}
