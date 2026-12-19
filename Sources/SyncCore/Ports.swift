import Foundation

/// Gegenstelle (Server). Austauschbar, damit die Engine ohne Netz getestet werden kann.
public protocol RemoteStore: Sendable {
    func list() async throws -> [String: FileState]
    func download(_ path: String, to url: URL) async throws
    /// `expecting`: Hash, den die Datei auf dem Server noch haben muss (nil = darf nicht existieren).
    func upload(_ path: String, from url: URL, expecting: String?) async throws -> FileState
    func delete(_ path: String) async throws
}

/// Letzter gemeinsamer Stand je Pfad.
public protocol BaseStore: Sendable {
    func all() throws -> [String: FileState]
    func set(_ path: String, _ state: FileState?) throws
}

public final class MemoryBaseStore: BaseStore, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [String: FileState] = [:]
    public init() {}
    public func all() throws -> [String: FileState] { lock.lock(); defer { lock.unlock() }; return map }
    public func set(_ path: String, _ state: FileState?) throws {
        lock.lock(); defer { lock.unlock() }
        map[path] = state
    }
}
