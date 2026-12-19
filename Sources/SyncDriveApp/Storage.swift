import Foundation
import Security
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
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SyncDrive")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static var config: URL { support.appendingPathComponent("config.json") }
    static func base(_ id: UUID) -> URL { support.appendingPathComponent("base-\(id.uuidString).json") }
}

enum Keychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "SyncDrive", kSecAttrAccount as String: account]
    }
    static func save(_ token: String, account: String) {
        SecItemDelete(query(account) as CFDictionary)
        var q = query(account); q[kSecValueData as String] = Data(token.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }
    static func load(account: String) -> String? {
        var q = query(account); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func delete(account: String) { SecItemDelete(query(account) as CFDictionary) }
}

/// Letzter gemeinsamer Stand als JSON-Datei. Schreibt gebündelt, nicht bei jeder Datei.
final class JSONBaseStore: BaseStore, @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var map: [String: FileState]
    private var scheduled = false

    init(url: URL) {
        self.url = url
        map = (try? JSONDecoder().decode([String: FileState].self, from: Data(contentsOf: url))) ?? [:]
    }
    func all() throws -> [String: FileState] { lock.lock(); defer { lock.unlock() }; return map }
    func set(_ path: String, _ state: FileState?) throws {
        lock.lock(); map[path] = state
        let need = !scheduled; scheduled = true
        lock.unlock()
        if need { DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { [self] in flush() } }
    }
    func flush() {
        lock.lock(); scheduled = false
        let data = try? JSONEncoder().encode(map)
        lock.unlock()
        if let data { try? data.write(to: url, options: .atomic) }
    }
}
