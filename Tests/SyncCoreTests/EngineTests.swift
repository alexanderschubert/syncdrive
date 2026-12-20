import Testing
import Foundation
@testable import SyncCore

actor FakeRemote: RemoteStore {
    var files: [String: Data] = [:]
    var seq: Int64 = 0
    private var log: [String: (seq: Int64, deleted: Bool)] = [:]
    private(set) var snapshotCalls = 0
    private(set) var changesCalls = 0
    /// Pfade, deren Herunterladen fehlschlagen soll
    var failDownloads: Set<String> = []

    private func touch(_ p: String, deleted: Bool) { seq += 1; log[p] = (seq, deleted) }
    private func state(_ d: Data) -> FileState { FileState(hash: Self.hash(d), size: Int64(d.count)) }

    func snapshot() async throws -> RemoteSnapshot {
        snapshotCalls += 1
        return RemoteSnapshot(seq: seq, files: files.mapValues(state))
    }
    func changes(since: Int64) async throws -> RemoteDelta {
        changesCalls += 1
        var changed: [String: FileState] = [:]; var deleted: Set<String> = []
        for (p, e) in log where e.seq > since {
            if e.deleted { deleted.insert(p) } else if let d = files[p] { changed[p] = state(d) }
        }
        return RemoteDelta(seq: seq, changed: changed, deleted: deleted)
    }
    func download(_ path: String, to url: URL) async throws {
        if failDownloads.contains(path) { throw SyncError.http(500) }
        guard let d = files[path] else { throw SyncError.http(404) }
        try d.write(to: url)
    }
    func upload(_ path: String, from url: URL, expecting: String?) async throws -> FileState {
        let cur = files[path].map(Self.hash)
        if expecting != cur { throw SyncError.preconditionFailed }
        let d = try Data(contentsOf: url); files[path] = d; touch(path, deleted: false)
        return state(d)
    }
    func delete(_ path: String) async throws { files[path] = nil; touch(path, deleted: true) }
    func put(_ p: String, _ s: String) { files[p] = Data(s.utf8); touch(p, deleted: false) }
    func remove(_ p: String) { files[p] = nil; touch(p, deleted: true) }
    func setFail(_ p: String, _ on: Bool) { if on { failDownloads.insert(p) } else { failDownloads.remove(p) } }
    func text(_ p: String) -> String? { files[p].flatMap { String(data: $0, encoding: .utf8) } }
    /// Server mit neuem Inhalt und neu vergebenen (niedrigen) Nummern, wie nach dem Zurückspielen einer Sicherung
    func resetServer(to contents: [String: String]) {
        files = contents.mapValues { Data($0.utf8) }; log = [:]; seq = 0
        for p in contents.keys.sorted() { touch(p, deleted: false) }
    }
    static func hash(_ d: Data) -> String {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! d.write(to: f); defer { try? FileManager.default.removeItem(at: f) }
        return try! LocalScanner.state(of: f).hash
    }
}

private func tmpDir() -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("sd-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}
private func write(_ root: URL, _ p: String, _ s: String) {
    let u = root.appendingPathComponent(p)
    try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! s.write(to: u, atomically: true, encoding: .utf8)
}
private func read(_ root: URL, _ p: String) -> String? { try? String(contentsOf: root.appendingPathComponent(p), encoding: .utf8) }

private func engine(_ root: URL, _ r: FakeRemote, _ b: BaseStore, mode: SyncMode = .twoWay, limit: Int = 50) -> SyncEngine {
    SyncEngine(root: root, remote: r, base: b, mode: mode, deleteLimit: limit,
               trash: { try FileManager.default.removeItem(at: $0) },
               now: { Date(timeIntervalSince1970: 1_797_000_000) })
}

@Suite struct EngineTests {
    @Test func uploadsAndDownloadsThenIsIdle() async throws {
        let root = tmpDir(); let r = FakeRemote(); let b = MemoryBaseStore()
        write(root, "a/lokal.txt", "L"); await r.put("fern.txt", "F")
        let rep = try await engine(root, r, b).run()
        #expect(rep.uploaded == ["a/lokal.txt"]); #expect(rep.downloaded == ["fern.txt"])
        #expect(read(root, "fern.txt") == "F"); #expect(await r.text("a/lokal.txt") == "L")
        let again = try await engine(root, r, b).run()
        #expect(again.isIdle)
    }

    @Test func conflictKeepsBothVersions() async throws {
        let root = tmpDir(); let r = FakeRemote(); let b = MemoryBaseStore()
        write(root, "x.txt", "v1"); _ = try await engine(root, r, b).run()
        write(root, "x.txt", "mac"); await r.put("x.txt", "server")
        let rep = try await engine(root, r, b).run()
        #expect(rep.conflicts == ["x.txt"])
        #expect(read(root, "x.txt") == "server")
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.contains("Konflikt Mac") }
        #expect(names.count == 1);
        #expect(read(root, names[0]) == "mac")
        #expect(await r.text(names[0]) == "mac")
        #expect(try await engine(root, r, b).run().isIdle)
    }

    @Test func deletionPropagatesBothWays() async throws {
        let root = tmpDir(); let r = FakeRemote(); let b = MemoryBaseStore()
        write(root, "a.txt", "A"); write(root, "b.txt", "B"); _ = try await engine(root, r, b).run()
        try FileManager.default.removeItem(at: root.appendingPathComponent("a.txt")); await r.remove("b.txt")
        let rep = try await engine(root, r, b).run()
        #expect(rep.deletedRemote == ["a.txt"]); #expect(rep.deletedLocal == ["b.txt"])
        #expect(read(root, "b.txt") == nil); #expect(await r.text("a.txt") == nil)
    }

    @Test func massDeletionIsBlocked() async throws {
        let root = tmpDir(); let r = FakeRemote(); let b = MemoryBaseStore()
        for i in 0..<5 { write(root, "f\(i).txt", "x\(i)") }
        _ = try await engine(root, r, b).run()
        for i in 0..<5 { try FileManager.default.removeItem(at: root.appendingPathComponent("f\(i).txt")) }
        await #expect(throws: SyncError.massDeletion(count: 5)) { try await engine(root, r, b, limit: 3).run() }
        #expect(await r.files.count == 5)
    }

    @Test func ignoredFilesAreNotSynced() async throws {
        let root = tmpDir(); let r = FakeRemote(); let b = MemoryBaseStore()
        write(root, ".DS_Store", "x"); write(root, "node_modules/p/i.js", "x"); write(root, "ok.txt", "x")
        _ = try await engine(root, r, b).run()
        #expect(await r.files.keys.sorted() == ["ok.txt"])
    }

    @Test func downloadOnlyNeverUploads() async throws {
        let root = tmpDir(); let r = FakeRemote(); let b = MemoryBaseStore()
        write(root, "lokal.txt", "L"); await r.put("fern.txt", "F")
        let rep = try await engine(root, r, b, mode: .downloadOnly).run()
        #expect(rep.uploaded.isEmpty); #expect(rep.downloaded == ["fern.txt"])
    }
}


extension SyncReport {
    /// Nichts hochgeladen, geladen, gelöscht oder fehlgeschlagen
    var isIdle: Bool {
        uploaded.isEmpty && downloaded.isEmpty && deletedLocal.isEmpty && deletedRemote.isEmpty && conflicts.isEmpty && failures.isEmpty
    }
}

@Suite struct IncrementalTests {
    @Test func secondRunUsesChangesNotSnapshot() async throws {
        let root = tmpDir(); let r = FakeRemote(); let b = MemoryBaseStore()
        write(root, "a.txt", "A")
        _ = try await engine(root, r, b).run()                 // erster Lauf: ganze Liste
        #expect(await r.snapshotCalls == 1)
        let rep = try await engine(root, r, b).run()           // zweiter Lauf: nur Änderungen
        #expect(rep.incremental); #expect(rep.isIdle)
        #expect(await r.snapshotCalls == 1); #expect(await r.changesCalls == 1)
    }

    @Test func picksUpRemoteChangeAndDeleteIncrementally() async throws {
        let root = tmpDir(); let r = FakeRemote(); let b = MemoryBaseStore()
        write(root, "bleibt.txt", "1"); write(root, "geht.txt", "2")
        _ = try await engine(root, r, b).run()
        await r.put("neu.txt", "N"); await r.put("bleibt.txt", "1b"); await r.remove("geht.txt")
        let rep = try await engine(root, r, b).run()
        #expect(rep.incremental)
        #expect(Set(rep.downloaded) == ["neu.txt", "bleibt.txt"])
        #expect(rep.deletedLocal == ["geht.txt"])
        #expect(read(root, "bleibt.txt") == "1b"); #expect(read(root, "geht.txt") == nil)
        #expect(await r.snapshotCalls == 1)
    }

    @Test func failedDownloadIsRetriedBecauseCursorStaysBehind() async throws {
        let root = tmpDir(); let r = FakeRemote(); let b = MemoryBaseStore()
        write(root, "x.txt", "x"); _ = try await engine(root, r, b).run()
        await r.put("kaputt.txt", "K"); await r.setFail("kaputt.txt", true)
        let bad = try await engine(root, r, b).run()
        #expect(bad.failures.keys.contains("kaputt.txt"))
        await r.setFail("kaputt.txt", false)
        let good = try await engine(root, r, b).run()          // muss die Datei noch einmal sehen
        #expect(good.downloaded == ["kaputt.txt"]); #expect(good.failures.isEmpty)
        #expect(read(root, "kaputt.txt") == "K")
    }

    /// Steht der Server niedriger als unser Stand (Datenbank aus älterer Sicherung), wird ganz neu abgeglichen.
    /// Steigt er danach wieder über unseren Stand, ist das an der Nummer nicht zu erkennen; dafür gibt es
    /// den Vollabgleich einmal pro Stunde (siehe fullListAgainAfterAnHour).
    @Test func serverResetFallsBackToFullList() async throws {
        let root = tmpDir(); let r = FakeRemote(); let b = MemoryBaseStore()
        await r.put("1.txt", "1"); await r.put("2.txt", "2"); await r.put("3.txt", "3")
        _ = try await engine(root, r, b).run()                 // Stand der Nummern: 3
        await r.resetServer(to: ["1.txt": "1"])                // Server steht jetzt bei 1
        let rep = try await engine(root, r, b).run()
        #expect(rep.incremental == false); #expect(await r.snapshotCalls == 2)
        #expect(rep.deletedLocal.contains("2.txt") && rep.deletedLocal.contains("3.txt"))
    }

    @Test func fullListAgainAfterAnHour() async throws {
        let root = tmpDir(); let r = FakeRemote(); let b = MemoryBaseStore()
        write(root, "a.txt", "A")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func eng(_ t: Date) -> SyncEngine {
            SyncEngine(root: root, remote: r, base: b, trash: { try FileManager.default.removeItem(at: $0) }, now: { t })
        }
        _ = try await eng(t0).run()
        _ = try await eng(t0.addingTimeInterval(600)).run()
        #expect(await r.snapshotCalls == 1)
        _ = try await eng(t0.addingTimeInterval(3700)).run()
        #expect(await r.snapshotCalls == 2)
    }

    @Test func ownUploadsAreNotTreatedAsRemoteChanges() async throws {
        let root = tmpDir(); let r = FakeRemote(); let b = MemoryBaseStore()
        write(root, "a.txt", "A"); _ = try await engine(root, r, b).run()
        write(root, "b.txt", "B")
        let up = try await engine(root, r, b).run()
        #expect(up.uploaded == ["b.txt"])
        let idle = try await engine(root, r, b).run()          // sieht b.txt als Änderung des Servers, aber gleicher Hash
        #expect(idle.isIdle)
    }
}
