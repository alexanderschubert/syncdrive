import Testing
import Foundation
@testable import SyncCore

#if os(macOS)
@Suite struct FolderWatcherTests {
    /// Wartet auf das erste Ereignis, höchstens `seconds`.
    private func gotEvent(_ w: FolderWatcher, within seconds: Double) async -> Bool {
        await withTaskGroup(of: Bool.self) { g in
            g.addTask { for await _ in w.events { return true }; return false }
            g.addTask { try? await Task.sleep(for: .seconds(seconds)); return false }
            let r = await g.next() ?? false
            g.cancelAll()
            return r
        }
    }

    @Test func reportsNewFileAndSubfolderChange() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sd-w-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let w = try #require(FolderWatcher(folder: dir, latency: 0.2))
        try await Task.sleep(for: .milliseconds(300))
        try "x".write(to: dir.appendingPathComponent("sub/a.txt"), atomically: true, encoding: .utf8)
        #expect(await gotEvent(w, within: 5))
        w.stop()
    }

    @Test func quietFolderGivesNoEvent() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sd-w-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Die Anlage des Ordners selbst darf nicht als Ereignis ankommen: auf langsamen Rechnern (CI) liefert
        // das Dateisystem sie sonst noch nach dem Start des Beobachters aus.
        try await Task.sleep(for: .seconds(1.5))
        let w = try #require(FolderWatcher(folder: dir, latency: 0.2))
        #expect(await gotEvent(w, within: 1.5) == false)
        w.stop()
    }
}
#endif

/// Mit echtem Server: SD_URL=http://127.0.0.1:18080 SD_INVITE=… SD_SHARE=doku swift test --filter Realtime
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SD_URL"] != nil)) struct RealtimeIntegrationTests {
    @Test func pushArrivesAfterUpload() async throws {
        let env = ProcessInfo.processInfo.environment
        let url = URL(string: env["SD_URL"]!)!
        let token = try await HTTPRemote.register(baseURL: url, invite: env["SD_INVITE"] ?? "", deviceName: "rt-test")
        let remote = HTTPRemote(baseURL: url, share: env["SD_SHARE"] ?? "doku", token: token)

        let got = Collector()
        let reader = Task { for try await seq in remote.events() { await got.add(seq) } }
        defer { reader.cancel() }

        #expect(await got.waitForCount(1, seconds: 5))
        let start = await got.values[0]

        let f = FileManager.default.temporaryDirectory.appendingPathComponent("rt-\(UUID().uuidString).txt")
        try "push".write(to: f, atomically: true, encoding: .utf8)
        _ = try await remote.upload("push-\(UUID().uuidString).txt", from: f, expecting: nil)

        #expect(await got.waitForCount(2, seconds: 5))
        #expect(await got.values.last! > start)
    }
}

actor Collector {
    var values: [Int64] = []
    func add(_ v: Int64) { values.append(v) }
    func waitForCount(_ n: Int, seconds: Double) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while values.count < n, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        return values.count >= n
    }
}
