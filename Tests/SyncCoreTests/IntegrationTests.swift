import Testing
import Foundation
@testable import SyncCore

/// Läuft nur, wenn ein echter Server erreichbar ist:
/// SD_URL=http://127.0.0.1:8080 SD_INVITE=… SD_SHARE=doku swift test --filter Integration
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SD_URL"] != nil)) struct IntegrationTests {
    @Test func endToEnd() async throws {
        let env = ProcessInfo.processInfo.environment
        let url = URL(string: env["SD_URL"]!)!
        let token = try await HTTPRemote.register(baseURL: url, invite: env["SD_INVITE"] ?? "", deviceName: "test-mac")
        let remote = HTTPRemote(baseURL: url, share: env["SD_SHARE"] ?? "doku", token: token)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sd-int-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let base = MemoryBaseStore()
        let e = SyncEngine(root: root, remote: remote, base: base, trash: { try FileManager.default.removeItem(at: $0) })

        try FileManager.default.createDirectory(at: root.appendingPathComponent("Ordner mit Leerzeichen"), withIntermediateDirectories: true)
        try "hallo äöü".write(to: root.appendingPathComponent("Ordner mit Leerzeichen/datei #1.txt"), atomically: true, encoding: .utf8)
        let r1 = try await e.run()
        #expect(r1.failures.isEmpty); #expect(r1.uploaded == ["Ordner mit Leerzeichen/datei #1.txt"])
        let r1b = try await e.run()
        #expect(r1b.isIdle); #expect(r1b.incremental)   // zweiter Lauf holt nur Änderungen

        let root2 = FileManager.default.temporaryDirectory.appendingPathComponent("sd-int2-\(UUID().uuidString)")
        let e2 = SyncEngine(root: root2, remote: remote, base: MemoryBaseStore())
        let r2 = try await e2.run()
        #expect(r2.failures.isEmpty); #expect(r2.downloaded.contains("Ordner mit Leerzeichen/datei #1.txt"))
        #expect(try String(contentsOf: root2.appendingPathComponent("Ordner mit Leerzeichen/datei #1.txt"), encoding: .utf8) == "hallo äöü")
    }
}
