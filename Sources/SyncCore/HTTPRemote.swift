import Foundation

/// Sprich die SyncDrive-API (siehe docs/API.md).
public struct HTTPRemote: RemoteStore {
    public let baseURL: URL
    public let share: String
    public let token: String
    let session: URLSession

    public init(baseURL: URL, share: String, token: String, session: URLSession = .shared) {
        self.baseURL = baseURL; self.share = share; self.token = token; self.session = session
    }

    public static func register(baseURL: URL, invite: String, deviceName: String, session: URLSession = .shared) async throws -> String {
        var req = URLRequest(url: baseURL.appendingPathComponent("v1/devices"))
        req.httpMethod = "POST"
        req.httpBody = try JSONEncoder().encode(["invite": invite, "name": deviceName])
        let (data, resp) = try await session.data(for: req)
        try check(resp)
        return try JSONDecoder().decode([String: String].self, from: data)["token"] ?? ""
    }

    public static func listShares(baseURL: URL, token: String, session: URLSession = .shared) async throws -> [String] {
        var req = URLRequest(url: baseURL.appendingPathComponent("v1/shares"))
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        try check(resp)
        return try JSONDecoder().decode([String: [String]].self, from: data)["shares"] ?? []
    }

    private struct ChangesResponse: Decodable { var seq: Int64; var changes: [Change] }
    private struct Change: Decodable { var path: String; var hash: String?; var size: Int64?; var deleted: Bool? }

    private func request(_ rel: String, method: String = "GET") -> URLRequest {
        var req = URLRequest(url: URL(string: baseURL.absoluteString.trimmingSuffix("/") + rel)!)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return req
    }

    private func filePath(_ p: String) -> String {
        let enc = p.split(separator: "/", omittingEmptySubsequences: false).map {
            String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
        }
        return "/v1/shares/\(share)/files/" + enc.joined(separator: "/")
    }

    static func check(_ resp: URLResponse) throws {
        guard let h = resp as? HTTPURLResponse else { throw SyncError.http(0) }
        if h.statusCode == 412 { throw SyncError.preconditionFailed }
        guard (200..<300).contains(h.statusCode) else { throw SyncError.http(h.statusCode) }
    }

    private func fetchChanges(since: Int64) async throws -> ChangesResponse {
        let (data, resp) = try await session.data(for: request("/v1/shares/\(share)/changes?since=\(since)"))
        try Self.check(resp)
        return try JSONDecoder().decode(ChangesResponse.self, from: data)
    }

    public func snapshot() async throws -> RemoteSnapshot {
        let r = try await fetchChanges(since: 0)
        var out: [String: FileState] = [:]
        for c in r.changes where c.deleted != true { out[c.path] = FileState(hash: c.hash ?? "", size: c.size ?? 0) }
        return RemoteSnapshot(seq: r.seq, files: out)
    }

    public func changes(since: Int64) async throws -> RemoteDelta {
        let r = try await fetchChanges(since: since)
        var changed: [String: FileState] = [:]
        var deleted: Set<String> = []
        for c in r.changes {
            if c.deleted == true { deleted.insert(c.path) } else { changed[c.path] = FileState(hash: c.hash ?? "", size: c.size ?? 0) }
        }
        return RemoteDelta(seq: r.seq, changed: changed, deleted: deleted)
    }

    public func download(_ path: String, to url: URL) async throws {
        let (tmp, resp) = try await session.download(for: request(filePath(path)))
        try Self.check(resp)
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: tmp, to: url)
    }

    public func upload(_ path: String, from url: URL, expecting: String?) async throws -> FileState {
        var req = request(filePath(path), method: "PUT")
        req.setValue(expecting ?? "none", forHTTPHeaderField: "If-Match")
        let (data, resp) = try await session.upload(for: req, fromFile: url)
        try Self.check(resp)
        let c = try JSONDecoder().decode(Change.self, from: data)
        return FileState(hash: c.hash ?? "", size: c.size ?? 0)
    }

    /// Push vom Server (Server-Sent Events): liefert die aktuelle Änderungsnummer sofort beim Verbinden
    /// und danach bei jeder Änderung. Bricht die Verbindung ab, endet der Strom mit einem Fehler;
    /// der Aufrufer verbindet sich nach einer Pause neu.
    public func events() -> AsyncThrowingStream<Int64, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    var req = request("/v1/shares/\(share)/events")
                    req.timeoutInterval = 120 // der Server schickt alle 25 s ein Lebenszeichen
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let (bytes, resp) = try await session.bytes(for: req)
                    try Self.check(resp)
                    for try await line in bytes.lines where line.hasPrefix("data:") {
                        let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if let d = json.data(using: .utf8),
                           let o = try? JSONDecoder().decode([String: Int64].self, from: d), let seq = o["seq"] {
                            cont.yield(seq)
                        }
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    public func delete(_ path: String) async throws {
        let (_, resp) = try await session.data(for: request(filePath(path), method: "DELETE"))
        try Self.check(resp)
    }
}

private extension String {
    func trimmingSuffix(_ s: String) -> String { hasSuffix(s) ? String(dropLast(s.count)) : self }
}
