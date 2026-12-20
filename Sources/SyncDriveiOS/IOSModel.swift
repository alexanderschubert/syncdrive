#if os(iOS)
import SwiftUI
import SyncCore

struct OfflineEntry: Codable, Hashable { var hash: String }

@MainActor @Observable
final class IOSModel {
    var serverURL = ""
    var deviceName = UIDevice.current.name
    var connected = false
    var shares: [String] = []
    var share = ""
    var files: [String: FileState] = [:]
    var loading = false
    var message: String?
    /// share -> Pfad -> Stand der Offline-Kopie
    var offline: [String: [String: OfflineEntry]] = [:]

    @ObservationIgnored private var token = ""
    private let defaults = UserDefaults.standard

    init() {
        let env = ProcessInfo.processInfo.environment
        serverURL = defaults.string(forKey: "serverURL") ?? ""
        share = defaults.string(forKey: "share") ?? ""
        if let d = defaults.data(forKey: "offline"), let o = try? JSONDecoder().decode([String: [String: OfflineEntry]].self, from: d) { offline = o }
        if let u = env["SD_TEST_URL"], let t = env["SD_TEST_TOKEN"] {  // nur für automatische Tests im Simulator
            serverURL = u; token = t; connected = true
        } else if !serverURL.isEmpty, let t = Keychain.load(account: serverURL) {
            token = t; connected = true
        }
        if connected { Task { await refresh() } }
    }

    private var baseURL: URL? { URL(string: serverURL) }
    private var remote: HTTPRemote? {
        guard let b = baseURL, !share.isEmpty else { return nil }
        return HTTPRemote(baseURL: b, share: share, token: token)
    }

    // MARK: Verbinden

    func connect(url: String, invite: String) async {
        message = nil
        guard let u = URL(string: url.trimmingCharacters(in: .whitespaces)), u.scheme != nil, u.host != nil else {
            message = "Die Adresse ist ungültig. Beispiel: http://tower.local:8080"; return
        }
        do {
            let t = try await HTTPRemote.register(baseURL: u, invite: invite, deviceName: deviceName)
            guard !t.isEmpty else { throw SyncError.http(0) }
            Keychain.save(t, account: u.absoluteString)
            serverURL = u.absoluteString; token = t; connected = true
            defaults.set(serverURL, forKey: "serverURL")
            await refresh()
        } catch SyncError.http(403) {
            message = "Der Einladungscode stimmt nicht."
        } catch {
            message = "Verbindung fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    func disconnect() {
        Keychain.delete(account: serverURL)
        token = ""; connected = false; shares = []; files = [:]
        try? FileManager.default.removeItem(at: offlineRoot)
        offline = [:]; saveOffline()
    }

    // MARK: Laden

    func refresh() async {
        guard connected, let b = baseURL else { return }
        loading = true; defer { loading = false }
        do {
            shares = try await HTTPRemote.listShares(baseURL: b, token: token)
            if !shares.contains(share) { share = shares.first ?? "" }
            defaults.set(share, forKey: "share")
            if let r = remote {
                files = try await r.snapshot().files
                message = nil
                await updateOfflineCopies()
            }
        } catch {
            message = "Der Server ist nicht erreichbar: \(error.localizedDescription)"
        }
    }

    func select(share s: String) async {
        share = s; defaults.set(s, forKey: "share"); files = [:]
        await refresh()
    }

    // MARK: Dateien

    private var offlineRoot: URL {
        let u = URL.applicationSupportDirectory.appendingPathComponent("Offline", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private var cacheRoot: URL { URL.cachesDirectory.appendingPathComponent("Vorschau", isDirectory: true) }

    func offlineURL(_ path: String, share s: String? = nil) -> URL {
        offlineRoot.appendingPathComponent(s ?? share).appendingPathComponent(path)
    }
    func isOffline(_ path: String) -> Bool { offline[share]?[path] != nil }

    /// Datei zum Ansehen: Offline-Kopie, sonst frisch geladen.
    func localURL(for path: String) async throws -> URL {
        if isOffline(path), FileManager.default.fileExists(atPath: offlineURL(path).path) { return offlineURL(path) }
        guard let r = remote else { throw SyncError.http(0) }
        let hash = files[path]?.hash.prefix(8) ?? "x"
        let dest = cacheRoot.appendingPathComponent("\(share)/\(hash)/\(path)")
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await r.download(path, to: dest)
        return dest
    }

    func toggleOffline(_ path: String) async {
        if isOffline(path) {
            offline[share]?[path] = nil
            try? FileManager.default.removeItem(at: offlineURL(path))
        } else if let r = remote, let st = files[path] {
            let dest = offlineURL(path)
            do {
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try await r.download(path, to: dest)
                offline[share, default: [:]][path] = OfflineEntry(hash: st.hash)
            } catch { message = "Offline speichern fehlgeschlagen: \(error.localizedDescription)" }
        }
        saveOffline()
    }

    private func updateOfflineCopies() async {
        guard let r = remote, var mine = offline[share] else { return }
        for (path, entry) in mine {
            guard let st = files[path] else {            // auf dem Server gelöscht
                mine[path] = nil; try? FileManager.default.removeItem(at: offlineURL(path)); continue
            }
            if st.hash != entry.hash {
                let dest = offlineURL(path)
                if (try? await r.download(path, to: dest)) != nil { mine[path] = OfflineEntry(hash: st.hash) }
            }
        }
        offline[share] = mine; saveOffline()
    }

    private func saveOffline() {
        if let d = try? JSONEncoder().encode(offline) { defaults.set(d, forKey: "offline") }
    }

    func upload(_ url: URL, to dir: String) async {
        guard let r = remote else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let path = dir.isEmpty ? url.lastPathComponent : dir + "/" + url.lastPathComponent
        do {
            let st = try await r.upload(path, from: url, expecting: files[path]?.hash)
            files[path] = st
        } catch SyncError.preconditionFailed {
            message = "„\(url.lastPathComponent)“ wurde inzwischen auf dem Server geändert. Aktualisiere die Liste und versuche es noch einmal."
        } catch {
            message = "Hochladen fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    func delete(_ path: String) async {
        guard let r = remote else { return }
        do {
            try await r.delete(path)
            files[path] = nil
            if isOffline(path) { await toggleOffline(path) }
        } catch { message = "Löschen fehlgeschlagen: \(error.localizedDescription)" }
    }
}
#endif
