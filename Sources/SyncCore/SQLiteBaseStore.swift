import Foundation
import SQLite3

/// Letzter gemeinsamer Stand in einer SQLite-Datei. Übersteht Neustarts der App.
public final class SQLiteBaseStore: BaseStore, @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSLock()

    public struct StoreError: Error, CustomStringConvertible {
        public let description: String
    }

    public init(url: URL) throws {
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unbekannt"
            sqlite3_close(db)
            throw StoreError(description: "SQLite öffnen fehlgeschlagen: \(msg)")
        }
        try exec("PRAGMA journal_mode=WAL")
        try exec("PRAGMA synchronous=NORMAL")
        try exec("CREATE TABLE IF NOT EXISTS base(path TEXT PRIMARY KEY NOT NULL, hash TEXT NOT NULL, size INTEGER NOT NULL)")
        try exec("CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY NOT NULL, value INTEGER NOT NULL)")
    }

    deinit { sqlite3_close(db) }

    private func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unbekannt"
            sqlite3_free(err)
            throw StoreError(description: msg)
        }
    }

    public func all() throws -> [String: FileState] {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT path, hash, size FROM base", -1, &stmt, nil) == SQLITE_OK else {
            throw StoreError(description: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        var out: [String: FileState] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let p = String(cString: sqlite3_column_text(stmt, 0))
            out[p] = FileState(hash: String(cString: sqlite3_column_text(stmt, 1)), size: sqlite3_column_int64(stmt, 2))
        }
        return out
    }

    public func set(_ path: String, _ state: FileState?) throws {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        let sql = state == nil ? "DELETE FROM base WHERE path = ?1"
                               : "INSERT OR REPLACE INTO base(path, hash, size) VALUES(?1, ?2, ?3)"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw StoreError(description: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self) // SQLITE_TRANSIENT
        sqlite3_bind_text(stmt, 1, path, -1, transient)
        if let s = state {
            sqlite3_bind_text(stmt, 2, s.hash, -1, transient)
            sqlite3_bind_int64(stmt, 3, s.size)
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw StoreError(description: String(cString: sqlite3_errmsg(db)))
        }
    }

    public func meta(_ key: String) throws -> Int64? {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key = ?1", -1, &stmt, nil) == SQLITE_OK else {
            throw StoreError(description: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        return sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : nil
    }

    public func setMeta(_ key: String, _ value: Int64) throws {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO meta(key, value) VALUES(?1, ?2)", -1, &stmt, nil) == SQLITE_OK else {
            throw StoreError(description: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        sqlite3_bind_int64(stmt, 2, value)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError(description: String(cString: sqlite3_errmsg(db))) }
    }

    /// Einmalige Übernahme aus dem alten JSON-Format.
    public func importIfEmpty(_ old: [String: FileState]) throws {
        guard try all().isEmpty, !old.isEmpty else { return }
        try exec("BEGIN")
        do { for (p, s) in old { try set(p, s) }; try exec("COMMIT") }
        catch { try? exec("ROLLBACK"); throw error }
    }
}
