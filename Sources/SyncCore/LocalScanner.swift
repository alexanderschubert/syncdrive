import Foundation
import CryptoKit

extension URL {
    /// Wie `resolvingSymlinksInPath`, aber ohne /private zu verlieren (passt zu FileManager.enumerator).
    var realPath: URL {
        guard let p = realpath(path, nil) else { return standardizedFileURL }
        defer { free(p) }
        return URL(fileURLWithPath: String(cString: p), isDirectory: true)
    }
}

public struct LocalScanner: Sendable {
    public var ignore: [String]
    public init(ignore: [String] = [".DS_Store", "*.tmp", ".sd-tmp-*", "node_modules"]) { self.ignore = ignore }

    func ignored(_ name: String) -> Bool {
        ignore.contains { p in
            if p.hasPrefix("*") { return name.hasSuffix(p.dropFirst()) }
            if p.hasSuffix("*") { return name.hasPrefix(p.dropLast()) }
            return name == p
        }
    }

    public func scan(root: URL) throws -> [String: FileState] {
        let root = root.realPath
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard let en = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: []) else { return [:] }
        var out: [String: FileState] = [:]
        for case let url as URL in en {
            let name = url.lastPathComponent
            let v = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            if ignored(name) {
                if v.isDirectory == true { en.skipDescendants() }
                continue
            }
            guard v.isRegularFile == true, url.path.hasPrefix(prefix) else { continue }
            out[String(url.path.dropFirst(prefix.count))] = try Self.state(of: url)
        }
        return out
    }

    public static func state(of url: URL) throws -> FileState {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while let chunk = try h.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
            size += Int64(chunk.count)
        }
        return FileState(hash: hasher.finalize().map { String(format: "%02x", $0) }.joined(), size: size)
    }
}
