import Foundation
import SyncCore

struct SyncTaskConfig: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var folder: String
    var share: String
    var mode: SyncMode
    var ignore: [String]
}

struct StoredConfig: Codable {
    var serverURL = ""
    var deviceName = Host.current().localizedName ?? "Mac"
    var tasks: [SyncTaskConfig] = []
}

enum Paths {
    static var support: URL {
        // SD_SUPPORT_DIR: eigener Ordner für Tests, damit die echte Konfiguration unberührt bleibt
        let base = ProcessInfo.processInfo.environment["SD_SUPPORT_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SyncDrive")
        let u = base
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static var config: URL { support.appendingPathComponent("config.json") }
    static var conflicts: URL { support.appendingPathComponent("conflicts.json") }
    static func base(_ id: UUID) -> URL { support.appendingPathComponent("base-\(id.uuidString).sqlite") }
    static func legacyBase(_ id: UUID) -> URL { support.appendingPathComponent("base-\(id.uuidString).json") }
}

/// Öffnet den SQLite-Speicher einer Aufgabe und übernimmt dabei einmalig den alten JSON-Stand.
func openBaseStore(for id: UUID) throws -> SQLiteBaseStore {
    let store = try SQLiteBaseStore(url: Paths.base(id))
    let legacy = Paths.legacyBase(id)
    if let data = try? Data(contentsOf: legacy), let old = try? JSONDecoder().decode([String: FileState].self, from: data) {
        try store.importIfEmpty(old)
        try? FileManager.default.removeItem(at: legacy)
    }
    return store
}
