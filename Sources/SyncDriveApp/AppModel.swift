import SwiftUI
import SyncCore

enum TaskState: Equatable {
    case idle, syncing, ok, conflict(Int), error(String)
}

struct TaskStatus: Equatable {
    var state: TaskState = .idle
    var lastSync: Date?
    var detail = ""
}

struct ActivityEntry: Identifiable {
    let id = UUID()
    let date: Date
    let task: String
    let text: String
    var isError = false
}

struct ConflictEntry: Identifiable, Codable {
    var id = UUID()
    let date: Date
    let task: String
    let original: URL
    let copy: URL?
}

enum ModelError: LocalizedError {
    case badURL
    var errorDescription: String? { "Die Adresse ist ungültig. Beispiel: http://tower.local:8080" }
}

@MainActor @Observable
final class AppModel {
    var tasks: [SyncTaskConfig] = []
    var status: [UUID: TaskStatus] = [:]
    var activity: [ActivityEntry] = []
    var conflicts: [ConflictEntry] = []
    var availableShares: [String] = []
    var serverURL = ""
    var deviceName = Host.current().localizedName ?? "Mac"
    var connected = false
    var paused = false
    var lastError: String?

    @ObservationIgnored private var token = ""
    @ObservationIgnored private var running: Set<UUID> = []
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private let demo = ProcessInfo.processInfo.environment["SD_DEMO"] != nil

    var interval: Int { UserDefaults.standard.object(forKey: "interval") as? Int ?? 60 }
    var deleteLimit: Int { UserDefaults.standard.object(forKey: "deleteLimit") as? Int ?? 50 }

    init() {
        if demo { loadDemo(); return }
        if let d = try? Data(contentsOf: Paths.config), let c = try? JSONDecoder().decode(StoredConfig.self, from: d) {
            serverURL = c.serverURL; deviceName = c.deviceName; tasks = c.tasks
        }
        if let d = try? Data(contentsOf: Paths.conflicts), let c = try? JSONDecoder().decode([ConflictEntry].self, from: d) {
            conflicts = c
        }
        if !serverURL.isEmpty, let t = Keychain.load(account: serverURL) { token = t; connected = true }
        startLoop()
        Task { await refreshShares() }
    }

    // MARK: Zusammenfassung

    var overall: (symbol: String, text: String) {
        if !connected { return ("exclamationmark.circle", "Nicht verbunden") }
        if paused { return ("pause.circle", "Pausiert") }
        let states = tasks.map { status[$0.id]?.state ?? .idle }
        if states.contains(where: { if case .error = $0 { return true } else { return false } }) { return ("xmark.circle", "Fehler bei der Synchronisierung") }
        if states.contains(.syncing) { return ("arrow.triangle.2.circlepath", "Synchronisiert…") }
        if !conflicts.isEmpty { return ("exclamationmark.triangle", "\(conflicts.count) Konflikt(e)") }
        return ("checkmark.circle", tasks.isEmpty ? "Noch keine Aufgabe" : "Alles aktuell")
    }

    // MARK: Server

    func connect(url: String, invite: String) async {
        lastError = nil
        do {
            guard let u = URL(string: url.trimmingCharacters(in: .whitespaces)), u.scheme != nil, u.host != nil else { throw ModelError.badURL }
            let t = try await HTTPRemote.register(baseURL: u, invite: invite, deviceName: deviceName)
            guard !t.isEmpty else { throw SyncError.http(0) }
            Keychain.save(t, account: u.absoluteString)
            serverURL = u.absoluteString; token = t; connected = true
            save(); await refreshShares(); startLoop()
        } catch SyncError.http(403) {
            lastError = "Der Einladungscode stimmt nicht."
        } catch {
            lastError = "Verbindung fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    func disconnect() {
        Keychain.delete(account: serverURL)
        token = ""; connected = false; availableShares = []
    }

    func refreshShares() async {
        guard connected, let u = URL(string: serverURL) else { return }
        availableShares = (try? await HTTPRemote.listShares(baseURL: u, token: token)) ?? availableShares
    }

    // MARK: Aufgaben

    func add(_ t: SyncTaskConfig) { tasks.append(t); save(); Task { await sync(t) } }
    func remove(_ t: SyncTaskConfig) {
        tasks.removeAll { $0.id == t.id }; status[t.id] = nil
        for ext in ["sqlite", "sqlite-wal", "sqlite-shm"] {
            try? FileManager.default.removeItem(at: Paths.base(t.id).deletingPathExtension().appendingPathExtension(ext))
        }
        conflicts.removeAll { $0.task == t.name }; saveConflicts(); save()
    }

    func save() {
        guard !demo else { return }
        let c = StoredConfig(serverURL: serverURL, deviceName: deviceName, tasks: tasks)
        try? JSONEncoder().encode(c).write(to: Paths.config, options: .atomic)
    }

    func saveConflicts() {
        guard !demo else { return }
        try? JSONEncoder().encode(conflicts).write(to: Paths.conflicts, options: .atomic)
    }

    // MARK: Sync

    func startLoop() {
        loop?.cancel()
        guard !demo else { return }
        loop = Task { [weak self] in
            await self?.syncAll()
            while !Task.isCancelled {
                let secs = self?.interval ?? 60
                try? await Task.sleep(for: .seconds(max(10, secs)))
                await self?.syncAll()
            }
        }
    }

    func syncAll() async {
        guard connected, !paused else { return }
        for t in tasks { await sync(t) }
    }

    func sync(_ t: SyncTaskConfig) async {
        guard connected, let base = URL(string: serverURL), !running.contains(t.id) else { return }
        running.insert(t.id); defer { running.remove(t.id) }
        var st = status[t.id] ?? TaskStatus()
        st.state = .syncing; status[t.id] = st

        let store: SQLiteBaseStore
        do { store = try openBaseStore(for: t.id) } catch {
            st.state = .error("Speicher nicht lesbar: \(error)"); status[t.id] = st
            note(t, "Der Sync-Stand ist nicht lesbar: \(error)", error: true)
            return
        }
        let engine = SyncEngine(
            root: URL(fileURLWithPath: t.folder),
            remote: HTTPRemote(baseURL: base, share: t.share, token: token),
            base: store, mode: t.mode, scanner: LocalScanner(ignore: t.ignore), deleteLimit: deleteLimit)
        do {
            let r = try await engine.run()
            log(t, r)
            st.lastSync = Date()
            if !r.failures.isEmpty {
                st.state = .error("\(r.failures.count) Datei(en) fehlgeschlagen")
            } else if !r.conflicts.isEmpty || conflicts.contains(where: { $0.task == t.name }) {
                st.state = .conflict(conflicts.filter { $0.task == t.name }.count)
            } else {
                st.state = .ok
            }
            st.detail = summary(r)
        } catch SyncError.massDeletion(let n) {
            st.state = .error("Angehalten: \(n) Dateien würden gelöscht")
            note(t, "Angehalten: \(n) Dateien würden gelöscht. Prüfe den Ordner und starte die Synchronisierung neu.", error: true)
        } catch {
            st.state = .error(error.localizedDescription)
            note(t, "Fehler: \(error.localizedDescription)", error: true)
        }
        status[t.id] = st
    }

    private func summary(_ r: SyncReport) -> String {
        var p: [String] = []
        if !r.uploaded.isEmpty { p.append("\(r.uploaded.count) hochgeladen") }
        if !r.downloaded.isEmpty { p.append("\(r.downloaded.count) geladen") }
        let d = r.deletedLocal.count + r.deletedRemote.count
        if d > 0 { p.append("\(d) gelöscht") }
        return p.isEmpty ? "Aktuell" : p.joined(separator: ", ")
    }

    private func note(_ t: SyncTaskConfig, _ text: String, error: Bool = false) {
        activity.insert(ActivityEntry(date: Date(), task: t.name, text: text, isError: error), at: 0)
        if activity.count > 500 { activity.removeLast(activity.count - 500) }
    }

    private func log(_ t: SyncTaskConfig, _ r: SyncReport) {
        for p in r.uploaded { note(t, "Hochgeladen: \(p)") }
        for p in r.downloaded { note(t, "Geladen: \(p)") }
        for p in r.deletedLocal { note(t, "Auf dem Mac gelöscht (Papierkorb): \(p)") }
        for p in r.deletedRemote { note(t, "Auf dem Server gelöscht (Papierkorb): \(p)") }
        let root = URL(fileURLWithPath: t.folder)
        for p in r.conflicts {
            note(t, "Konflikt: \(p)", error: false)
            conflicts.insert(ConflictEntry(date: Date(), task: t.name, original: root.appendingPathComponent(p),
                                           copy: r.conflictCopies[p].map { root.appendingPathComponent($0) }), at: 0)
        }
        for (p, why) in r.failures { note(t, "Fehlgeschlagen: \(p) (\(why))", error: true) }
        if !r.conflicts.isEmpty { saveConflicts() }
    }

    func resolve(_ c: ConflictEntry) { conflicts.removeAll { $0.id == c.id }; saveConflicts() }

    // MARK: Demo für Vorschau

    private func loadDemo() {
        connected = true; serverURL = "http://tower.local:8080"
        let a = SyncTaskConfig(name: "Dokumente", folder: "~/Documents/Sync", share: "dokumente", mode: .twoWay, ignore: [])
        let b = SyncTaskConfig(name: "Fotos", folder: "~/Pictures/Sync", share: "fotos", mode: .twoWay, ignore: [])
        let c = SyncTaskConfig(name: "Projekte", folder: "~/Developer/Sync", share: "projekte", mode: .twoWay, ignore: [])
        let d = SyncTaskConfig(name: "Backup", folder: "~/Desktop/Backup", share: "backup", mode: .uploadOnly, ignore: [])
        tasks = [a, b, c, d]
        let now = Date()
        status = [a.id: TaskStatus(state: .ok, lastSync: now.addingTimeInterval(-120), detail: "Aktuell"),
                  b.id: TaskStatus(state: .syncing, lastSync: now.addingTimeInterval(-300), detail: "38 von 120"),
                  c.id: TaskStatus(state: .conflict(1), lastSync: now.addingTimeInterval(-60), detail: "1 Konflikt"),
                  d.id: TaskStatus(state: .ok, lastSync: now.addingTimeInterval(-900), detail: "Aktuell")]
        availableShares = ["backup", "dokumente", "fotos", "projekte"]
        conflicts = [ConflictEntry(date: now.addingTimeInterval(-60), task: "Projekte",
                                   original: URL(fileURLWithPath: "/Users/demo/Developer/Sync/Budget 2027.numbers"),
                                   copy: URL(fileURLWithPath: "/Users/demo/Developer/Sync/Budget 2027 (Konflikt Mac, 2026-12-19).numbers"))]
        activity = [
            ActivityEntry(date: now.addingTimeInterval(-60), task: "Projekte", text: "Konflikt: Budget 2027.numbers"),
            ActivityEntry(date: now.addingTimeInterval(-70), task: "Fotos", text: "Hochgeladen: 2026/IMG_4812.heic"),
            ActivityEntry(date: now.addingTimeInterval(-120), task: "Dokumente", text: "Geladen: Verträge/Mietvertrag.pdf"),
            ActivityEntry(date: now.addingTimeInterval(-900), task: "Backup", text: "Hochgeladen: Desktop/Notizen.txt"),
            ActivityEntry(date: now.addingTimeInterval(-1500), task: "Dokumente", text: "Fehlgeschlagen: scan.pdf (Server nicht erreichbar)", isError: true)]
    }
}
