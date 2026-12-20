import Testing
import Foundation
@testable import SyncCore

private func tmpFile() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("sd-\(UUID().uuidString).sqlite")
}

@Suite struct SQLiteTests {
    @Test func setGetOverwriteDelete() throws {
        let s = try SQLiteBaseStore(url: tmpFile())
        try s.set("a/ü ö.txt", FileState(hash: "h1", size: 5))
        try s.set("b", FileState(hash: "h2", size: 0))
        try s.set("a/ü ö.txt", FileState(hash: "h3", size: 7))
        try s.set("b", nil)
        #expect(try s.all() == ["a/ü ö.txt": FileState(hash: "h3", size: 7)])
    }

    @Test func metaSurvivesReopen() throws {
        let u = tmpFile()
        do { let s = try SQLiteBaseStore(url: u); try s.setMeta("cursor", 42); try s.setMeta("cursor", 43) }
        let s2 = try SQLiteBaseStore(url: u)
        #expect(try s2.meta("cursor") == 43); #expect(try s2.meta("fehlt") == nil)
    }

    @Test func survivesReopen() throws {
        let u = tmpFile()
        do { let s = try SQLiteBaseStore(url: u); try s.set("x", FileState(hash: "h", size: 1)) }
        #expect(try SQLiteBaseStore(url: u).all() == ["x": FileState(hash: "h", size: 1)])
    }

    @Test func importOnlyWhenEmpty() throws {
        let s = try SQLiteBaseStore(url: tmpFile())
        try s.importIfEmpty(["a": FileState(hash: "1", size: 1)])
        try s.importIfEmpty(["b": FileState(hash: "2", size: 2)])
        #expect(try s.all().keys.sorted() == ["a"])
    }

    /// Neustart der App: neue Engine, neuer Store auf derselben Datei, derselbe Server.
    @Test func engineAfterRestartDoesNotReuploadOrConflict() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "A".write(to: root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let remote = FakeRemote(); await remote.put("b.txt", "B")
        let dbURL = tmpFile()

        func engine() throws -> SyncEngine {
            SyncEngine(root: root, remote: remote, base: try SQLiteBaseStore(url: dbURL),
                       trash: { try FileManager.default.removeItem(at: $0) })
        }
        let r1 = try await engine().run()
        #expect(r1.uploaded == ["a.txt"]); #expect(r1.downloaded == ["b.txt"])
        let r2 = try await engine().run()          // "Neustart"
        #expect(r2.isIdle)

        // Löschen nach Neustart wird als Löschung erkannt, nicht als Neuanlage
        try FileManager.default.removeItem(at: root.appendingPathComponent("a.txt"))
        let r3 = try await engine().run()
        #expect(r3.deletedRemote == ["a.txt"])
    }
}
