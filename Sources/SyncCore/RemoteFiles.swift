import Foundation

/// Ein Eintrag in einem Ordner auf dem Server.
public struct RemoteEntry: Sendable, Identifiable, Hashable {
    public var id: String { path }
    public let name: String
    /// Pfad relativ zur Freigabe
    public let path: String
    public let isFolder: Bool
    public let size: Int64
    public let modified: Date

    public init(name: String, path: String, isFolder: Bool, size: Int64, modified: Date) {
        self.name = name; self.path = path; self.isFolder = isFolder; self.size = size; self.modified = modified
    }
}

public enum RemotePath {
    public static func join(_ dir: String, _ name: String) -> String { dir.isEmpty ? name : dir + "/" + name }
    public static func parent(_ path: String) -> String {
        guard let i = path.lastIndex(of: "/") else { return "" }
        return String(path[..<i])
    }
    /// Erlaubte Namen für neue Ordner und beim Umbenennen
    public static func isValidName(_ n: String) -> Bool {
        !n.isEmpty && n != "." && n != ".." && !n.contains("/") && !n.contains("\\") && n != ".syncdrive-trash"
    }
    /// "Bild.jpg" → "Bild 2.jpg", wenn der Name schon vergeben ist (wie im Finder).
    public static func freeName(_ name: String, taken: Set<String>) -> String {
        let lower = Set(taken.map { $0.lowercased() })
        if !lower.contains(name.lowercased()) { return name }
        let ns = name as NSString
        let ext = ns.pathExtension, stem = ext.isEmpty ? name : ns.deletingPathExtension
        var n = 2
        while true {
            let c = "\(stem) \(n)" + (ext.isEmpty ? "" : ".\(ext)")
            if !lower.contains(c.lowercased()) { return c }
            n += 1
        }
    }
}

/// Funktionen des Dateimanagers.
extension HTTPRemote {
    private struct ListResponse: Decodable {
        struct Item: Decodable { var name: String; var dir: Bool; var size: Int64; var mtime: Date }
        var entries: [Item]
    }

    private func send(_ rel: String, method: String, body: [String: String]? = nil) async throws -> Data {
        var req = request(rel, method: method)
        if let body { req.httpBody = try JSONEncoder().encode(body) }
        let (data, resp) = try await session.data(for: req)
        if (resp as? HTTPURLResponse)?.statusCode == 409 { throw SyncError.alreadyExists }
        try Self.check(resp)
        return data
    }

    private var shareBase: String { "/v1/shares/\(share)" }

    public func listDirectory(_ dir: String) async throws -> [RemoteEntry] {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~/"))
        let q = dir.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        let data = try await send("\(shareBase)/list?path=\(q)", method: "GET")
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try dec.decode(ListResponse.self, from: data).entries.map {
            RemoteEntry(name: $0.name, path: RemotePath.join(dir, $0.name), isFolder: $0.dir, size: $0.size, modified: $0.mtime)
        }
    }

    public func makeFolder(_ path: String) async throws {
        _ = try await send(filePath(path).replacingOccurrences(of: "\(shareBase)/files/", with: "\(shareBase)/folders/"), method: "POST")
    }

    public func move(from: String, to: String) async throws {
        _ = try await send("\(shareBase)/move", method: "POST", body: ["from": from, "to": to])
    }

    /// In den Papierkorb des Servers. Liefert die Kennung, mit der sich das zurücknehmen lässt.
    public func trash(_ path: String) async throws -> String {
        struct R: Decodable { var trash: String }
        return try JSONDecoder().decode(R.self, from: try await send(filePath(path), method: "DELETE")).trash
    }

    public func restore(trash: String, path: String) async throws {
        _ = try await send("\(shareBase)/restore", method: "POST", body: ["trash": trash, "path": path])
    }

    /// Datei oder ganzen Ordner vom Mac nach `dir` hochladen. Vorhandenes wird nie überschrieben,
    /// stattdessen bekommt das Neue eine Nummer. Symbolische Links werden ausgelassen.
    public func uploadItem(_ url: URL, into dir: String, progress: @Sendable (String) async -> Void = { _ in }) async throws {
        let taken = Set(try await listDirectory(dir).map(\.name))
        try await put(url, as: RemotePath.freeName(url.lastPathComponent, taken: taken), in: dir, progress: progress)
    }

    private func put(_ url: URL, as name: String, in dir: String, progress: @Sendable (String) async -> Void) async throws {
        let v = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if v.isSymbolicLink == true { return }
        let target = RemotePath.join(dir, name)
        await progress(name)
        if v.isDirectory == true {
            try await makeFolder(target)
            for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            where child.lastPathComponent != ".DS_Store" {
                try await put(child, as: child.lastPathComponent, in: target, progress: progress)
            }
        } else {
            _ = try await upload(target, from: url, expecting: nil)
        }
    }

    /// Datei oder Ordner in einen Ordner auf dem Mac laden; vorhandene Dateien dort bleiben unberührt.
    @discardableResult
    public func downloadItem(_ entry: RemoteEntry, into folder: URL, progress: @Sendable (String) async -> Void = { _ in }) async throws -> URL {
        let taken = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        let dest = folder.appendingPathComponent(RemotePath.freeName(entry.name, taken: taken))
        try await fetch(entry, to: dest, progress: progress)
        return dest
    }

    private func fetch(_ entry: RemoteEntry, to dest: URL, progress: @Sendable (String) async -> Void) async throws {
        await progress(entry.name)
        if entry.isFolder {
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: false)
            for child in try await listDirectory(entry.path) {
                guard RemotePath.isValidName(child.name) else { continue } // Namen vom Server nie als Pfad verwenden
                try await fetch(child, to: dest.appendingPathComponent(child.name), progress: progress)
            }
        } else {
            try await download(entry.path, to: dest)
        }
    }
}
