import Foundation

/// Ordneransicht aus der flachen Dateiliste des Servers.
public enum FileTree {
    public struct Entry: Equatable, Sendable, Identifiable {
        public var id: String { path }
        public let name: String
        public let path: String
        public let isFolder: Bool
        /// Datei: Größe; Ordner: Summe aller Dateien darin
        public let size: Int64
        /// Nur bei Ordnern: Anzahl aller Dateien darin
        public let count: Int
    }

    /// Inhalt von `dir` ("" = Wurzel, sonst z. B. "Fotos/2026"): Ordner zuerst, dann Dateien, jeweils nach Name.
    public static func listing(of files: [String: FileState], in dir: String) -> [Entry] {
        let prefix = dir.isEmpty ? "" : dir + "/"
        var folders: [String: (size: Int64, count: Int)] = [:]
        var items: [Entry] = []
        for (path, st) in files where path.hasPrefix(prefix) {
            let rest = path.dropFirst(prefix.count)
            if let slash = rest.firstIndex(of: "/") {
                let name = String(rest[..<slash])
                var f = folders[name] ?? (0, 0)
                f.size += st.size; f.count += 1
                folders[name] = f
            } else {
                items.append(Entry(name: String(rest), path: path, isFolder: false, size: st.size, count: 0))
            }
        }
        let dirs = folders.map { Entry(name: $0.key, path: prefix + $0.key, isFolder: true, size: $0.value.size, count: $0.value.count) }
        func byName(_ a: Entry, _ b: Entry) -> Bool { a.name.localizedStandardCompare(b.name) == .orderedAscending }
        return dirs.sorted(by: byName) + items.sorted(by: byName)
    }
}
