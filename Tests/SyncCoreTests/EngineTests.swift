import Testing
import Foundation
@testable import SyncCore

actor FakeRemote: RemoteStore {
    var files: [String: Data] = [:]
    func list() async throws -> [String: FileState] {
        files.mapValues { FileState(hash: Self.hash($0), size: Int64($0.count)) }
    }
    func download(_ path: String, to url: URL) async throws {
        guard let d = files[path] else { throw SyncError.http(404) }
        try d.write(to: url)
    }
    func upload(_ path: String, from url: URL, expecting: String?) async throws -> FileState {
        let cur = files[path].map(Self.hash)
        if expecting != cur { throw SyncError.preconditionFailed }
        let d = try Data(contentsOf: url); files[path] = d
        return FileState(hash: Self.hash(d), size: Int64(d.count))
    }
    func delete(_ path: String) async throws { files[path] = nil }
    func put(_ p: String, _ s: String) { files[p] = Data(s.utf8) }
    func text(_ p: String) -> String? { files[p].flatMap { String(data: $0, encoding: .utf8) } }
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
        #expect(again == SyncReport())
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
        #expect(try await engine(root, r, b).run() == SyncReport())
    }

    @Test func deletionPropagatesBothWays() async throws {
        let root = tmpDir(); let r = FakeRemote(); let b = MemoryBaseStore()
        write(root, "a.txt", "A"); write(root, "b.txt", "B"); _ = try await engine(root, r, b).run()
        try FileManager.default.removeItem(at: root.appendingPathComponent("a.txt")); await r.delete2("b.txt")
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

extension FakeRemote { func delete2(_ p: String) { files[p] = nil } }
