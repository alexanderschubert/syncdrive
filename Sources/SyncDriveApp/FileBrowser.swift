import SwiftUI
import UniformTypeIdentifiers
import SyncCore

/// Zustand der Ansicht „Dateien“: eine Freigabe, ein geöffneter Ordner.
@MainActor @Observable
final class FileBrowser {
    private(set) var share = ""
    private(set) var folder = ""
    private(set) var entries: [RemoteEntry] = []
    var selection: Set<RemoteEntry.ID> = []
    var search = ""
    var order = [KeyPathComparator(\RemoteEntry.name, comparator: .localizedStandard)]
    private(set) var loading = false
    var message: String?
    /// Was gerade übertragen wird
    private(set) var progress: String?
    /// Zuletzt in den Papierkorb Gelegtes, für „Widerrufen“
    private(set) var lastTrashed: [(stamp: String, path: String)] = []
    var preview: URL?
    var naming: Naming?

    /// Blatt für einen neuen Namen
    struct Naming: Identifiable {
        let id = UUID()
        let entry: RemoteEntry? // nil: neuer Ordner
    }

    @ObservationIgnored var remoteFor: (String) -> HTTPRemote? = { _ in nil }
    private var remote: HTTPRemote? { share.isEmpty ? nil : remoteFor(share) }

    /// Ordner zuerst, dann nach der gewählten Spalte, gefiltert durch die Suche
    var rows: [RemoteEntry] {
        let shown = search.isEmpty ? entries : entries.filter { $0.name.localizedStandardContains(search) }
        let sorted = shown.sorted(using: order)
        return sorted.filter(\.isFolder) + sorted.filter { !$0.isFolder }
    }

    var selected: [RemoteEntry] { rows.filter { selection.contains($0.id) } }
    var canGoUp: Bool { !folder.isEmpty }

    func open(share s: String) async {
        if s != share { share = s; folder = ""; entries = []; selection = []; search = ""; lastTrashed = [] }
        await reload()
    }

    func go(to path: String) async {
        folder = path; selection = []; search = ""; entries = []
        await reload()
    }

    func reload() async {
        guard let remote else { return }
        let asked = (share, folder)
        loading = true; defer { loading = false }
        do {
            let list = try await remote.listDirectory(asked.1)
            guard asked == (share, folder) else { return } // inzwischen woanders
            entries = list
            selection.formIntersection(list.map(\.id))
            message = nil
        } catch SyncError.http(404) where !asked.1.isEmpty {
            await go(to: RemotePath.parent(asked.1)) // der Ordner wurde anderswo entfernt
        } catch {
            message = "Ordner kann nicht geladen werden: \(describe(error))"
        }
    }

    private func describe(_ error: Error) -> String {
        switch error {
        case SyncError.alreadyExists, SyncError.preconditionFailed: return "Den Namen gibt es schon."
        case SyncError.http(401): return "Nicht angemeldet. Verbinde dich neu."
        case SyncError.http(let code): return "Der Server meldet Fehler \(code)."
        default: return error.localizedDescription
        }
    }

    // MARK: Ansehen und laden

    /// Lädt die Datei in einen Zwischenordner und liefert dessen Adresse.
    private func cached(_ e: RemoteEntry) async throws -> URL {
        guard let remote else { throw SyncError.http(0) }
        let stamp = Int(e.modified.timeIntervalSince1970)
        let dir = URL.cachesDirectory.appendingPathComponent("SyncDrive/\(share)/\(stamp)-\(e.size)/\(RemotePath.parent(e.path))")
        let file = dir.appendingPathComponent(e.name)
        if !FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try await remote.download(e.path, to: file)
        }
        return file
    }

    func open(_ e: RemoteEntry) async {
        if e.isFolder { await go(to: e.path); return }
        await working("„\(e.name)“ wird geladen…") { NSWorkspace.shared.open(try await self.cached(e)) }
    }

    func quickLook() async {
        guard let e = selected.first(where: { !$0.isFolder }) else { return }
        await working("„\(e.name)“ wird geladen…") { self.preview = try await self.cached(e) }
    }

    func download(_ list: [RemoteEntry]) async {
        guard !list.isEmpty, let remote else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "Laden"
        guard panel.runModal() == .OK, let target = panel.url else { return }
        await working("Wird geladen…") {
            var saved: [URL] = []
            for e in list { saved.append(try await remote.downloadItem(e, into: target, progress: self.report("Wird geladen"))) }
            NSWorkspace.shared.activateFileViewerSelecting(saved)
        }
    }

    /// Für das Ziehen in den Finder: erst laden, wenn losgelassen wird.
    func dragItem(_ e: RemoteEntry) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = e.name
        guard !e.isFolder, let remote else { return provider }
        let type = UTType(filenameExtension: (e.name as NSString).pathExtension) ?? .data
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { done in
            let task = Task {
                do {
                    let dir = URL.temporaryDirectory.appendingPathComponent("SyncDrive-Ziehen/\(UUID().uuidString)")
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let file = dir.appendingPathComponent(e.name)
                    try await remote.download(e.path, to: file)
                    done(file, false, nil)
                } catch { done(nil, false, error) }
            }
            let p = Progress(totalUnitCount: 1)
            p.cancellationHandler = { task.cancel() }
            return p
        }
        return provider
    }

    // MARK: Hochladen und ordnen

    func chooseAndUpload() async {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        panel.prompt = "Hochladen"
        guard panel.runModal() == .OK else { return }
        await upload(panel.urls)
    }

    func upload(_ urls: [URL]) async {
        guard let remote, !urls.isEmpty else { return }
        let target = folder
        await working("Wird hochgeladen…") {
            for u in urls { try await remote.uploadItem(u, into: target, progress: self.report("Wird hochgeladen")) }
        }
        await reload()
    }

    func name(_ entry: RemoteEntry?, _ name: String) async {
        guard let remote else { return }
        let target = RemotePath.join(entry.map { RemotePath.parent($0.path) } ?? folder, name)
        await working(entry == nil ? "Ordner wird angelegt…" : "Wird umbenannt…") {
            if let entry { try await remote.move(from: entry.path, to: target) } else { try await remote.makeFolder(target) }
        }
        await reload()
        if entries.contains(where: { $0.path == target }) { selection = [target] }
    }

    func trash(_ list: [RemoteEntry], undo: UndoManager?) async {
        guard let remote, !list.isEmpty else { return }
        var done: [(stamp: String, path: String)] = []
        await working("Wird in den Papierkorb gelegt…") {
            for e in list { done.append((try await remote.trash(e.path), e.path)) }
        }
        lastTrashed = done
        if !done.isEmpty {
            undo?.registerUndo(withTarget: self) { browser in Task { @MainActor in await browser.restoreTrashed() } }
            undo?.setActionName("In den Papierkorb")
        }
        await reload()
    }

    func restoreTrashed() async {
        guard let remote, !lastTrashed.isEmpty else { return }
        let list = lastTrashed
        lastTrashed = []
        await working("Wird wiederhergestellt…") {
            for item in list { try await remote.restore(trash: item.stamp, path: item.path) }
        }
        await reload()
    }

    private func report(_ verb: String) -> @Sendable (String) async -> Void {
        { [weak self] name in await MainActor.run { self?.progress = "\(verb): \(name)" } }
    }

    private func working(_ title: String, _ job: () async throws -> Void) async {
        progress = title; message = nil
        defer { progress = nil }
        do { try await job() } catch { message = describe(error) }
    }

    /// Nur für die Vorschau (SD_DEMO)
    func loadDemo(share s: String) {
        share = s
        let now = Date()
        func e(_ n: String, _ folder: Bool, _ size: Int64, _ age: Double) -> RemoteEntry {
            RemoteEntry(name: n, path: n, isFolder: folder, size: size, modified: now.addingTimeInterval(-age))
        }
        entries = [e("Steuer 2026", true, 0, 90_000), e("Verträge", true, 0, 700_000), e("Budget 2027.numbers", false, 2_400_000, 3_600),
                   e("Mietvertrag.pdf", false, 1_200_000, 100_000), e("Notizen.txt", false, 4_096, 400_000),
                   e("Ein sehr langer Dateiname mit vielen Wörtern, der gekürzt werden muss (Entwurf 3).docx", false, 88_000, 900_000)]
        selection = ["Mietvertrag.pdf"]
    }
}
