import Foundation

/// Gegenstelle (Server). Austauschbar, damit die Engine ohne Netz getestet werden kann.
/// Vollständiger Stand der Freigabe plus aktuelle Änderungsnummer des Servers.
public struct RemoteSnapshot: Sendable, Equatable {
    public var seq: Int64
    public var files: [String: FileState]
    public init(seq: Int64, files: [String: FileState]) { self.seq = seq; self.files = files }
}

/// Nur das, was seit einer Änderungsnummer neu ist.
public struct RemoteDelta: Sendable, Equatable {
    public var seq: Int64
    public var changed: [String: FileState]
    public var deleted: Set<String>
    public init(seq: Int64, changed: [String: FileState], deleted: Set<String>) {
        self.seq = seq; self.changed = changed; self.deleted = deleted
    }
}

public protocol RemoteStore: Sendable {
    func snapshot() async throws -> RemoteSnapshot
    func changes(since: Int64) async throws -> RemoteDelta
    func download(_ path: String, to url: URL) async throws
    /// `expecting`: Hash, den die Datei auf dem Server noch haben muss (nil = darf nicht existieren).
    func upload(_ path: String, from url: URL, expecting: String?) async throws -> FileState
    func delete(_ path: String) async throws
}

/// Letzter gemeinsamer Stand je Pfad.
public protocol BaseStore: Sendable {
    func all() throws -> [String: FileState]
    func set(_ path: String, _ state: FileState?) throws
    /// Kleine Werte neben dem Stand (Änderungsnummer des Servers, Zeitpunkt des letzten Vollabgleichs).
    func meta(_ key: String) throws -> Int64?
    func setMeta(_ key: String, _ value: Int64) throws
}

public final class MemoryBaseStore: BaseStore, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [String: FileState] = [:]
    private var metaMap: [String: Int64] = [:]
    public init() {}
    public func meta(_ key: String) throws -> Int64? { lock.lock(); defer { lock.unlock() }; return metaMap[key] }
    public func setMeta(_ key: String, _ value: Int64) throws { lock.lock(); defer { lock.unlock() }; metaMap[key] = value }
    public func all() throws -> [String: FileState] { lock.lock(); defer { lock.unlock() }; return map }
    public func set(_ path: String, _ state: FileState?) throws {
        lock.lock(); defer { lock.unlock() }
        map[path] = state
    }
}
