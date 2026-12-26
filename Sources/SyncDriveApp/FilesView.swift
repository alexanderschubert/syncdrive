import SwiftUI
import QuickLook
import SyncCore

/// „Dateien“: eine Freigabe durchsuchen und verwalten.
struct FilesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undo
    let share: String

    var body: some View {
        @Bindable var browser = model.browser
        table
            .navigationTitle(browser.folder.isEmpty ? share : (browser.folder as NSString).lastPathComponent)
            .searchable(text: $browser.search, placement: .toolbar, prompt: "In diesem Ordner suchen")
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom, spacing: 0) { statusBar }
            .overlay { emptyState }
            .quickLookPreview($browser.preview)
            .sheet(item: $browser.naming) { NameSheet(entry: $0.entry) }
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                Task { await browser.upload(files) }
                return !files.isEmpty
            }
            .task(id: share) { await watch() }
    }

    /// Öffnet die Freigabe und lädt neu, sobald der Server eine Änderung meldet.
    private func watch() async {
        await model.browser.open(share: share)
        while !Task.isCancelled {
            guard let remote = model.remote(share: share) else { return }
            var first = true
            do {
                for try await _ in remote.events() {
                    if first { first = false; continue }
                    await model.browser.reload()
                }
            } catch { /* Verbindung weg: später neu */ }
            try? await Task.sleep(for: .seconds(10))
        }
    }

    private var table: some View {
        @Bindable var browser = model.browser
        return Table(of: RemoteEntry.self, selection: $browser.selection, sortOrder: $browser.order) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { e in
                Label {
                    Text(e.name).lineLimit(1).truncationMode(.middle).help(e.name)
                } icon: {
                    Image(systemName: e.isFolder ? "folder.fill" : fileSymbol(e.name))
                        .foregroundStyle(e.isFolder ? Color.accentColor : .secondary)
                }
            }
            .width(min: 200, ideal: 340)
            TableColumn("Geändert", value: \.modified) { e in
                Text(e.modified, format: .dateTime.day().month().year().hour().minute()).foregroundStyle(.secondary)
            }
            .width(min: 120, ideal: 140)
            TableColumn("Größe", value: \.size) { e in
                Text(e.isFolder ? "—" : ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file))
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            .width(min: 70, ideal: 80)
        } rows: {
            ForEach(browser.rows) { e in
                TableRow(e).itemProvider { browser.dragItem(e) }
            }
        }
        .contextMenu(forSelectionType: RemoteEntry.ID.self) { ids in
            menu(for: browser.rows.filter { ids.contains($0.id) })
        } primaryAction: { ids in
            if let e = browser.rows.first(where: { ids.contains($0.id) }) { Task { await browser.open(e) } }
        }
        .onDeleteCommand { Task { await browser.trash(browser.selected, undo: undo) } }
        .onKeyPress(.space) { Task { await browser.quickLook() }; return .handled }
    }

    @ViewBuilder private func menu(for list: [RemoteEntry]) -> some View {
        let browser = model.browser
        if list.isEmpty {
            Button("Neuer Ordner") { browser.naming = .init(entry: nil) }
            Button("Hochladen…") { Task { await browser.chooseAndUpload() } }
        } else {
            if list.count == 1, let e = list.first {
                Button("Öffnen") { Task { await browser.open(e) } }
                if !e.isFolder { Button("Übersicht") { browser.selection = [e.id]; Task { await browser.quickLook() } } }
            }
            Button("Laden…") { Task { await browser.download(list) } }
            if list.count == 1, let e = list.first { Button("Umbenennen…") { browser.naming = .init(entry: e) } }
            Divider()
            Button("In den Papierkorb") { Task { await browser.trash(list, undo: undo) } }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        let browser = model.browser
        ToolbarItem(placement: .navigation) {
            Button { Task { await browser.go(to: RemotePath.parent(browser.folder)) } } label: {
                Label("Zurück", systemImage: "chevron.left")
            }
            .disabled(!browser.canGoUp)
            .help("Zum übergeordneten Ordner (⌘↑)")
            .keyboardShortcut(.upArrow, modifiers: .command)
        }
        ToolbarItemGroup {
            Button { browser.naming = .init(entry: nil) } label: { Label("Neuer Ordner", systemImage: "folder.badge.plus") }
                .help("Neuen Ordner anlegen (⇧⌘N)")
            Button { Task { await browser.chooseAndUpload() } } label: { Label("Hochladen", systemImage: "square.and.arrow.up") }
                .help("Dateien oder Ordner hochladen (⇧⌘U)")
        }
        ToolbarItemGroup {
            Button { Task { await browser.download(browser.selected) } } label: { Label("Laden", systemImage: "square.and.arrow.down") }
                .help("Auswahl auf den Mac laden").disabled(browser.selection.isEmpty)
            Button { Task { await browser.trash(browser.selected, undo: undo) } } label: { Label("In den Papierkorb", systemImage: "trash") }
                .help("Auswahl in den Papierkorb des Servers legen (⌫)").disabled(browser.selection.isEmpty)
        }
    }

    @ViewBuilder private var emptyState: some View {
        let browser = model.browser
        if browser.loading && browser.entries.isEmpty {
            ProgressView()
        } else if browser.rows.isEmpty && browser.message == nil {
            if !browser.search.isEmpty {
                ContentUnavailableView.search(text: browser.search)
            } else {
                ContentUnavailableView {
                    Label("Ordner ist leer", systemImage: "folder")
                } description: {
                    Text("Ziehe Dateien aus dem Finder hierher.")
                } actions: {
                    Button("Hochladen…") { Task { await browser.chooseAndUpload() } }
                }
            }
        }
    }

    /// Pfadleiste, Fortschritt, Fehler und „Widerrufen“
    private var statusBar: some View {
        let browser = model.browser
        let parts = browser.folder.split(separator: "/").map(String.init)
        return VStack(spacing: 0) {
            Divider()
            HStack(spacing: 4) {
                Button(share) { Task { await browser.go(to: "") } }.buttonStyle(.plain)
                ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    Button(part) { Task { await browser.go(to: parts[0...i].joined(separator: "/")) } }
                        .buttonStyle(.plain).lineLimit(1)
                }
                Spacer(minLength: 12)
                if let p = browser.progress {
                    ProgressView().controlSize(.small)
                    Text(p).lineLimit(1).truncationMode(.middle)
                } else if let m = browser.message {
                    Label(m, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).lineLimit(1).help(m)
                    Button("Erneut laden") { Task { await browser.reload() } }
                } else if !browser.lastTrashed.isEmpty {
                    Text(browser.lastTrashed.count == 1 ? "In den Papierkorb gelegt" : "\(browser.lastTrashed.count) Objekte im Papierkorb")
                    Button("Widerrufen") { Task { await browser.restoreTrashed() } }
                } else {
                    Text("\(browser.rows.count) \(browser.rows.count == 1 ? "Objekt" : "Objekte")")
                }
            }
            .font(.callout).foregroundStyle(.secondary)
            .padding(.horizontal, 12).frame(height: 30)
        }
        .background(.bar)
    }
}

func fileSymbol(_ name: String) -> String {
    switch (name as NSString).pathExtension.lowercased() {
    case "pdf": return "doc.richtext"
    case "jpg", "jpeg", "png", "heic", "gif", "webp": return "photo"
    case "mp4", "mov", "m4v", "mkv": return "film"
    case "mp3", "m4a", "wav", "flac": return "music.note"
    case "zip", "gz", "tar", "7z": return "doc.zipper"
    case "txt", "md", "rtf", "docx", "pages": return "doc.text"
    case "numbers", "xlsx", "csv": return "tablecells"
    default: return "doc"
    }
}

/// Blatt für „Neuer Ordner“ und „Umbenennen“
struct NameSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let entry: RemoteEntry?
    @State private var name = ""
    @FocusState private var focused: Bool

    private var valid: Bool { RemotePath.isValidName(name) && name != entry?.name }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(entry == nil ? "Neuer Ordner" : "„\(entry!.name)“ umbenennen").font(.headline).lineLimit(2)
            TextField("Name", text: $name).focused($focused).frame(width: 340)
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(entry == nil ? "Anlegen" : "Umbenennen") {
                    let n = name, e = entry
                    dismiss()
                    Task { await model.browser.name(e, n) }
                }
                .keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .padding(20)
        .onAppear { name = entry?.name ?? "Neuer Ordner"; focused = true }
    }
}
