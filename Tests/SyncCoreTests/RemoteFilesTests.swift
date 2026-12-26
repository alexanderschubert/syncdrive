import Testing
import Foundation
@testable import SyncCore

@Suite struct RemotePathTests {
    @Test func freeNameNumbersLikeFinder() {
        #expect(RemotePath.freeName("a.txt", taken: []) == "a.txt")
        #expect(RemotePath.freeName("a.txt", taken: ["A.TXT"]) == "a 2.txt")
        #expect(RemotePath.freeName("a.txt", taken: ["a.txt", "a 2.txt"]) == "a 3.txt")
        #expect(RemotePath.freeName("Ordner", taken: ["Ordner"]) == "Ordner 2")
    }
    @Test func namesAndParents() {
        #expect(RemotePath.parent("a/b/c") == "a/b"); #expect(RemotePath.parent("a") == "")
        #expect(RemotePath.join("", "x") == "x"); #expect(RemotePath.join("a", "x") == "a/x")
        for bad in ["", ".", "..", "a/b", "a\\b", ".syncdrive-trash"] { #expect(!RemotePath.isValidName(bad)) }
        #expect(RemotePath.isValidName("Verträge 2026"))
    }
}

/// Mit echtem Server: SD_URL=… SD_INVITE=… swift test --filter ManagerIntegration
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SD_URL"] != nil)) struct ManagerIntegrationTests {
    @Test func uploadRenameTrashRestoreDownload() async throws {
        let env = ProcessInfo.processInfo.environment
        let url = URL(string: env["SD_URL"]!)!
        let token = try await HTTPRemote.register(baseURL: url, invite: env["SD_INVITE"] ?? "", deviceName: "fm")
        let r = HTTPRemote(baseURL: url, share: env["SD_SHARE"] ?? "doku", token: token)
        let fm = FileManager.default
        let top = fm.temporaryDirectory.appendingPathComponent("fm-\(UUID().uuidString)")
        let src = top.appendingPathComponent("Mappe & Co #1")
        try fm.createDirectory(at: src.appendingPathComponent("leer"), withIntermediateDirectories: true)
        try "inhalt".write(to: src.appendingPathComponent("ä.txt"), atomically: true, encoding: .utf8)

        let area = "fm-\(UUID().uuidString.prefix(8))"
        try await r.makeFolder(area)
        await #expect(throws: SyncError.alreadyExists) { try await r.makeFolder(area) }
        try await r.uploadItem(src, into: area)
        try await r.uploadItem(src, into: area) // zweites Mal: neuer Name, nichts überschrieben
        #expect(try await r.listDirectory(area).map(\.name) == ["Mappe & Co #1", "Mappe & Co #1 2"])
        let inner = try await r.listDirectory("\(area)/Mappe & Co #1")
        #expect(inner.map(\.name) == ["leer", "ä.txt"]); #expect(inner[0].isFolder); #expect(inner[1].size == 6)

        try await r.move(from: "\(area)/Mappe & Co #1 2", to: "\(area)/Kopie")
        let stamp = try await r.trash("\(area)/Kopie")
        #expect(try await r.listDirectory(area).map(\.name) == ["Mappe & Co #1"])
        try await r.restore(trash: stamp, path: "\(area)/Kopie")
        #expect(try await r.listDirectory(area).map(\.name) == ["Kopie", "Mappe & Co #1"])

        let out = top.appendingPathComponent("out")
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let folder = try await r.listDirectory(area)[0]
        let got = try await r.downloadItem(folder, into: out)
        #expect(try String(contentsOf: got.appendingPathComponent("ä.txt"), encoding: .utf8) == "inhalt")
        #expect(fm.fileExists(atPath: got.appendingPathComponent("leer").path))
        _ = try await r.trash(area)
    }
}
