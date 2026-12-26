import Foundation

public struct SyncReport: Equatable, Sendable {
    public var uploaded: [String] = []
    public var downloaded: [String] = []
    public var deletedLocal: [String] = []
    public var deletedRemote: [String] = []
    public var conflicts: [String] = []
    /// Originalpfad -> Pfad der gesicherten Mac-Version
    public var conflictCopies: [String: String] = [:]
    public var failures: [String: String] = [:]
    /// true, wenn nur die Änderungen seit dem letzten Lauf geholt wurden (nicht die ganze Dateiliste)
    public var incremental = false
    public init() {}
}

public enum SyncError: Error, Equatable {
    case massDeletion(count: Int)
    case hashMismatch(String)
    case http(Int)
    case preconditionFailed
    case alreadyExists
}

public actor SyncEngine {
    private let root: URL
    private let remote: RemoteStore
    private let base: BaseStore
    private let mode: SyncMode
    private let scanner: LocalScanner
    private let deleteLimit: Int
    private let trash: @Sendable (URL) throws -> Void
    private let now: @Sendable () -> Date
    private let fullEvery: TimeInterval

    public init(
        root: URL, remote: RemoteStore, base: BaseStore, mode: SyncMode = .twoWay,
        scanner: LocalScanner = LocalScanner(), deleteLimit: Int = 50,
        trash: @escaping @Sendable (URL) throws -> Void = SyncEngine.defaultTrash,
        now: @escaping @Sendable () -> Date = { Date() },
        fullEvery: TimeInterval = 3600
    ) {
        self.fullEvery = fullEvery
        self.root = root.realPath; self.remote = remote; self.base = base
        self.mode = mode; self.scanner = scanner; self.deleteLimit = deleteLimit
        self.trash = trash; self.now = now
    }

    /// Mac: in den Papierkorb. iOS hat keinen Papierkorb für Apps: dort wird gelöscht.
    public static let defaultTrash: @Sendable (URL) throws -> Void = { url in
        #if os(macOS)
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        #else
        try FileManager.default.removeItem(at: url)
        #endif
    }

    private func url(_ p: String) -> URL { root.appendingPathComponent(p) }

    /// Stand der Gegenstelle: meist nur die Änderungen seit dem letzten Lauf (über die Änderungsnummer des Servers),
    /// sonst – beim ersten Lauf, einmal pro Stunde als Sicherheitsnetz, oder wenn der Server zurückgesetzt wurde – die ganze Liste.
    private func remoteState(base baseMap: [String: FileState]) async throws -> (files: [String: FileState], seq: Int64, incremental: Bool, full: Bool) {
        let cursor = try base.meta("cursor")   // nil = noch nie abgeglichen; 0 ist ein gültiger Stand (leere Freigabe)
        let lastFull = try base.meta("lastFull") ?? 0
        let due = now().timeIntervalSince1970 - Double(lastFull) >= fullEvery
        if let cursor, !due {
            let d = try await remote.changes(since: cursor)
            if d.seq >= cursor {
                var files = baseMap
                for p in d.deleted { files[p] = nil }
                for (p, st) in d.changed { files[p] = st }
                return (files, d.seq, true, false)
            }
            // Der Server steht niedriger als unser Stand (z. B. Datenbank zurückgespielt): ganz neu abgleichen
        }
        let snap = try await remote.snapshot()
        return (snap.files, snap.seq, false, true)
    }

    public func run() async throws -> SyncReport {
        let local = try scanner.scan(root: root)
        let baseMap = try base.all()
        let state = try await remoteState(base: baseMap)
        let remoteList = state.files
        let actions = SyncPlanner.plan(local: local, remote: remoteList, base: baseMap, mode: mode)

        let deletes = actions.filter {
            if case .deleteLocal = $0 { return true }
            if case .deleteRemote = $0 { return true }
            return false
        }.count
        if deletes > deleteLimit { throw SyncError.massDeletion(count: deletes) }

        var report = SyncReport()
        report.incremental = state.incremental
        for action in actions {
            do { try await perform(action, local: local, remote: remoteList, report: &report) }
            catch { report.failures[path(of: action)] = String(describing: error) }
        }
        // Die Nummer nur weiterschieben, wenn alles geklappt hat – sonst holt der nächste Lauf die Änderungen erneut.
        if report.failures.isEmpty {
            try base.setMeta("cursor", state.seq)
            if state.full { try base.setMeta("lastFull", Int64(now().timeIntervalSince1970)) }
        }
        return report
    }

    private func path(of a: SyncAction) -> String {
        switch a {
        case .upload(let p), .download(let p), .deleteLocal(let p), .deleteRemote(let p), .conflict(let p), .forget(let p): return p
        }
    }

    private func perform(
        _ a: SyncAction, local: [String: FileState], remote remoteList: [String: FileState], report: inout SyncReport
    ) async throws {
        switch a {
        case .upload(let p):
            let st = try await remote.upload(p, from: url(p), expecting: remoteList[p]?.hash)
            try base.set(p, st); report.uploaded.append(p)
        case .download(let p):
            try await fetch(p, expected: remoteList[p]!)
            try base.set(p, remoteList[p]); report.downloaded.append(p)
        case .deleteLocal(let p):
            try trash(url(p)); try base.set(p, nil); report.deletedLocal.append(p)
        case .deleteRemote(let p):
            try await remote.delete(p); try base.set(p, nil); report.deletedRemote.append(p)
        case .forget(let p):
            try base.set(p, nil)
        case .conflict(let p):
            let copy = conflictName(p, taken: Set(local.keys).union(remoteList.keys))
            try FileManager.default.moveItem(at: url(p), to: url(copy))
            let st = try await remote.upload(copy, from: url(copy), expecting: nil)
            try await fetch(p, expected: remoteList[p]!)
            try base.set(copy, st); try base.set(p, remoteList[p])
            report.conflicts.append(p); report.conflictCopies[p] = copy
        }
    }

    private func fetch(_ p: String, expected: FileState) async throws {
        let dest = url(p)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = dest.deletingLastPathComponent().appendingPathComponent(".sd-tmp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try await remote.download(p, to: tmp)
        guard try LocalScanner.state(of: tmp).hash == expected.hash else { throw SyncError.hashMismatch(p) }
        if FileManager.default.fileExists(atPath: dest.path) {
            _ = try FileManager.default.replaceItemAt(dest, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: dest)
        }
    }

    func conflictName(_ p: String, taken: Set<String>) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        let day = f.string(from: now())
        let ns = p as NSString
        let dir = ns.deletingLastPathComponent, file = ns.lastPathComponent as NSString
        let ext = file.pathExtension, stem = file.deletingPathExtension
        var n = 0
        while true {
            let suffix = n == 0 ? "" : " \(n + 1)"
            let name = "\(stem) (Konflikt Mac, \(day)\(suffix))" + (ext.isEmpty ? "" : ".\(ext)")
            let full = dir.isEmpty ? name : "\(dir)/\(name)"
            if !taken.contains(full) { return full }
            n += 1
        }
    }
}
