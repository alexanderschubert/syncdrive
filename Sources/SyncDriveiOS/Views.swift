#if os(iOS)
import SwiftUI
import SyncCore
import QuickLook

struct RootView: View {
    @Environment(IOSModel.self) private var model
    var body: some View {
        if model.connected {
            TabView {
                FilesTab().tabItem { Label("Dateien", systemImage: "folder") }
                OfflineTab().tabItem { Label("Offline", systemImage: "arrow.down.circle") }
                MoreTab().tabItem { Label("Mehr", systemImage: "gearshape") }
            }
        } else {
            ConnectView()
        }
    }
}

// MARK: Verbinden

struct ConnectView: View {
    @Environment(IOSModel.self) private var model
    @State private var url = ""
    @State private var invite = ""
    @State private var busy = false

    var body: some View {
        @Bindable var m = model
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 34)).foregroundStyle(.white)
                            .frame(width: 72, height: 72).background(Color.accentColor, in: RoundedRectangle(cornerRadius: 18))
                        Text("Mit deinem Unraid verbinden").font(.headline)
                        Text("Den Einladungscode findest du im Log des Containers.")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                }
                Section {
                    TextField("Adresse", text: $url, prompt: Text("http://tower.local:8080"))
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    SecureField("Einladungscode", text: $invite).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Gerätename", text: $m.deviceName)
                }
                Section {
                    Button {
                        busy = true
                        Task { await model.connect(url: url, invite: invite); busy = false }
                    } label: {
                        HStack { Text("Verbinden"); if busy { Spacer(); ProgressView() } }
                    }
                    .disabled(url.isEmpty || invite.isEmpty || busy)
                    if let msg = model.message { Text(msg).font(.footnote).foregroundStyle(.red) }
                }
            }
            .navigationTitle("SyncDrive")
        }
    }
}

// MARK: Dateien

struct FilesTab: View {
    @Environment(IOSModel.self) private var model
    var body: some View {
        NavigationStack {
            FolderView(dir: "")
                .navigationDestination(for: String.self) { FolderView(dir: $0) }
        }
    }
}

struct FolderView: View {
    @Environment(IOSModel.self) private var model
    let dir: String
    @State private var preview: URL?
    @State private var importing = false
    @State private var toDelete: String?
    @State private var busyPath: String?

    private var entries: [FileTree.Entry] { FileTree.listing(of: model.files, in: dir) }
    private var title: String { dir.isEmpty ? (model.share.isEmpty ? "Dateien" : model.share) : (dir as NSString).lastPathComponent }

    var body: some View {
        List {
            if let msg = model.message { Text(msg).font(.footnote).foregroundStyle(.red) }
            ForEach(entries) { e in
                if e.isFolder {
                    NavigationLink(value: e.path) {
                        HStack(spacing: 12) {
                            Image(systemName: "folder.fill").font(.title3).foregroundStyle(Color.accentColor).frame(width: 28)
                            VStack(alignment: .leading) {
                                Text(e.name)
                                Text("\(e.count) \(e.count == 1 ? "Datei" : "Dateien")").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    Button { open(e.path) } label: { FileRow(entry: e, offline: model.isOffline(e.path), busy: busyPath == e.path) }
                        .foregroundStyle(.primary)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { toDelete = e.path } label: { Label("Löschen", systemImage: "trash") }
                        }
                        .swipeActions(edge: .leading) {
                            Button { Task { await model.toggleOffline(e.path) } } label: {
                                Label(model.isOffline(e.path) ? "Offline entfernen" : "Offline halten",
                                      systemImage: model.isOffline(e.path) ? "icloud.slash" : "arrow.down.circle")
                            }.tint(.green)
                        }
                }
            }
        }
        .overlay {
            if model.loading && model.files.isEmpty { ProgressView() }
            else if entries.isEmpty && !model.loading {
                ContentUnavailableView(dir.isEmpty ? "Noch keine Dateien" : "Ordner ist leer", systemImage: "tray",
                                       description: Text(dir.isEmpty ? "Lege Dateien auf dem Unraid ab oder lade welche hoch." : ""))
            }
        }
        .refreshable { await model.refresh() }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if dir.isEmpty && model.shares.count > 1 {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        ForEach(model.shares, id: \.self) { s in
                            Button { Task { await model.select(share: s) } } label: {
                                Label(s, systemImage: s == model.share ? "checkmark" : "externaldrive")
                            }
                        }
                    } label: { Label("Freigabe", systemImage: "externaldrive") }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { importing = true } label: { Label("Hochladen", systemImage: "plus") }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { Task { for u in urls { await model.upload(u, to: dir) } } }
        }
        .quickLookPreview($preview)
        .confirmationDialog("Datei löschen?", isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }),
                            titleVisibility: .visible, presenting: toDelete) { p in
            Button("In den Papierkorb des Servers", role: .destructive) { Task { await model.delete(p) } }
        } message: { p in Text((p as NSString).lastPathComponent) }
    }

    private func open(_ path: String) {
        busyPath = path
        Task {
            defer { busyPath = nil }
            do { preview = try await model.localURL(for: path) }
            catch { model.message = "Öffnen fehlgeschlagen: \(error.localizedDescription)" }
        }
    }
}

struct FileRow: View {
    let entry: FileTree.Entry
    let offline: Bool
    let busy: Bool
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon(entry.name)).font(.title3).foregroundStyle(.secondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name).lineLimit(1).truncationMode(.middle)
                Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if busy { ProgressView() }
            else if offline { Image(systemName: "checkmark.icloud.fill").foregroundStyle(.green).accessibilityLabel("Offline verfügbar") }
        }
    }
    private func icon(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": return "doc.richtext"
        case "jpg", "jpeg", "png", "heic", "gif", "webp": return "photo"
        case "mp4", "mov", "m4v": return "film"
        case "mp3", "m4a", "wav", "flac": return "music.note"
        case "zip", "gz", "tar", "7z": return "doc.zipper"
        case "txt", "md", "rtf": return "doc.text"
        case "numbers", "xlsx", "csv": return "tablecells"
        default: return "doc"
        }
    }
}

// MARK: Offline

struct OfflineTab: View {
    @Environment(IOSModel.self) private var model
    @State private var preview: URL?
    private var paths: [String] { (model.offline[model.share]?.keys.sorted()) ?? [] }

    var body: some View {
        NavigationStack {
            List(paths, id: \.self) { p in
                Button { preview = model.offlineURL(p) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.icloud.fill").foregroundStyle(.green).frame(width: 28)
                        VStack(alignment: .leading) {
                            Text((p as NSString).lastPathComponent).lineLimit(1)
                            Text(p).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                        }
                    }
                }
                .foregroundStyle(.primary)
                .swipeActions { Button(role: .destructive) { Task { await model.toggleOffline(p) } } label: { Label("Entfernen", systemImage: "icloud.slash") } }
            }
            .overlay {
                if paths.isEmpty {
                    ContentUnavailableView("Nichts offline", systemImage: "arrow.down.circle",
                                           description: Text("Wische in der Dateiliste nach rechts, um eine Datei offline zu halten."))
                }
            }
            .navigationTitle("Offline")
            .quickLookPreview($preview)
        }
    }
}

// MARK: Mehr

struct MoreTab: View {
    @Environment(IOSModel.self) private var model
    @State private var confirm = false
    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    LabeledContent("Adresse", value: model.serverURL)
                    LabeledContent("Freigaben", value: model.shares.isEmpty ? "–" : model.shares.joined(separator: ", "))
                    LabeledContent("Dateien", value: "\(model.files.count)")
                }
                Section {
                    Button("Liste aktualisieren") { Task { await model.refresh() } }
                    Button("Abmelden", role: .destructive) { confirm = true }
                } footer: {
                    Text("Beim Abmelden werden auch die Offline-Kopien auf diesem Gerät entfernt.")
                }
            }
            .navigationTitle("Mehr")
            .confirmationDialog("Abmelden?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Abmelden", role: .destructive) { model.disconnect() }
            }
        }
    }
}
#endif
