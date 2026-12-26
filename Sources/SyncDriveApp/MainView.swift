import SwiftUI
import SyncCore

enum Pane: Hashable { case tasks, activity, conflicts, settings, files(String) }

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var pane: Pane = ProcessInfo.processInfo.environment["SD_PANE"].flatMap {
        ["tasks": Pane.tasks, "activity": .activity, "conflicts": .conflicts, "settings": .settings, "files": .files("dokumente")][$0]
    } ?? .tasks

    @ObservedObject private var filesMenu = FilesMenuState.shared

    private func isFiles(_ p: Pane) -> Bool { if case .files = p { return true } else { return false } }

    var body: some View {
        NavigationSplitView {
            List(selection: $pane) {
                if model.connected && !model.availableShares.isEmpty {
                    Section("Dateien") {
                        ForEach(model.availableShares, id: \.self) { name in
                            Label(name, systemImage: "externaldrive").tag(Pane.files(name))
                        }
                    }
                }
                Section("Synchronisierung") {
                    Label("Sync-Aufgaben", systemImage: "arrow.triangle.2.circlepath").tag(Pane.tasks)
                    Label("Aktivität", systemImage: "list.bullet.rectangle").tag(Pane.activity)
                    Label("Konflikte", systemImage: "exclamationmark.triangle")
                        .badge(model.conflicts.count).tag(Pane.conflicts)
                }
                Section("Server") {
                    Label(model.serverURL.isEmpty ? "Server" : (URL(string: model.serverURL)?.host() ?? "Server"), systemImage: "server.rack").tag(Pane.settings)
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
            .onAppear { filesMenu.active = isFiles(pane) }
            .onChange(of: pane) { filesMenu.active = isFiles(pane) }
            .task { await model.refreshShares() }
        } detail: {
            switch pane {
            case .tasks: TasksView()
            case .activity: ActivityView()
            case .conflicts: ConflictsView()
            case .settings: SettingsView()
            case .files(let share):
                if model.connected { FilesView(share: share).id(share) } else { TasksView() }
            }
        }
    }
}

// MARK: Status-Darstellung

func statusLabel(_ s: TaskStatus?) -> (text: String, symbol: String, color: Color) {
    switch s?.state ?? .idle {
    case .idle: return ("Wartet", "clock", .secondary)
    case .syncing: return (s?.detail.isEmpty == false ? "Synchronisiert · \(s!.detail)" : "Synchronisiert…", "arrow.triangle.2.circlepath", .accentColor)
    case .ok: return ("Aktuell", "checkmark.circle.fill", .green)
    case .conflict(let n): return ("\(n) Konflikt\(n == 1 ? "" : "e")", "exclamationmark.triangle.fill", .orange)
    case .error(let m): return (m, "xmark.octagon.fill", .red)
    }
}

func modeSymbol(_ m: SyncMode) -> (symbol: String, text: String) {
    switch m {
    case .twoWay: return ("arrow.left.arrow.right", "Zwei-Wege")
    case .uploadOnly: return ("arrow.up", "Nur hochladen")
    case .downloadOnly: return ("arrow.down", "Nur laden")
    }
}

// MARK: Sync-Aufgaben

struct TasksView: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false
    @State private var selection: SyncTaskConfig.ID?

    var body: some View {
        Group {
            if !model.connected {
                ContentUnavailableView("Noch nicht verbunden", systemImage: "server.rack",
                                       description: Text("Verbinde dich zuerst mit deinem Unraid-Server."))
            } else if model.tasks.isEmpty {
                ContentUnavailableView {
                    Label("Starte deine erste Sync-Aufgabe", systemImage: "folder.badge.plus")
                } description: {
                    Text("Wähle einen Mac-Ordner und eine Freigabe auf dem Unraid.")
                } actions: {
                    Button("Aufgabe erstellen") { adding = true }.buttonStyle(.borderedProminent)
                }
            } else {
                Table(model.tasks, selection: $selection) {
                    TableColumn("Mac-Ordner") { t in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.name).fontWeight(.medium)
                            Text(t.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    TableColumn("Freigabe") { t in Text(t.share) }.width(min: 80, ideal: 110)
                    TableColumn("Status") { t in
                        let s = statusLabel(model.status[t.id])
                        Label(s.text, systemImage: s.symbol).foregroundStyle(s.color).lineLimit(1)
                    }.width(min: 150, ideal: 200)
                    TableColumn("Modus") { t in
                        Label(modeSymbol(t.mode).text, systemImage: modeSymbol(t.mode).symbol).labelStyle(.iconOnly).help(modeSymbol(t.mode).text)
                    }.width(50)
                }
                .contextMenu(forSelectionType: SyncTaskConfig.ID.self) { ids in
                    if let t = model.tasks.first(where: { ids.contains($0.id) }) {
                        Button("Jetzt synchronisieren") { Task { await model.sync(t) } }
                        Button("Im Finder zeigen") { NSWorkspace.shared.open(URL(fileURLWithPath: (t.folder as NSString).expandingTildeInPath)) }
                        Divider()
                        Button("Aufgabe entfernen", role: .destructive) { model.remove(t) }
                    }
                }
            }
        }
        .navigationTitle("Sync-Aufgaben")
        .toolbar {
            ToolbarItemGroup {
                Button { Task { await model.syncAll() } } label: { Label("Jetzt synchronisieren", systemImage: "arrow.clockwise") }
                    .disabled(!model.connected)
                Button { adding = true } label: { Label("Aufgabe erstellen", systemImage: "plus") }
                    .disabled(!model.connected)
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Label(model.connected ? "Verbunden mit \(URL(string: model.serverURL)?.host() ?? "Server")" : "Nicht verbunden",
                      systemImage: model.connected ? "powerplug" : "powerplug.portrait")
                    .foregroundStyle(.secondary)
                Spacer()
                if let last = model.status.values.compactMap(\.lastSync).max() {
                    Text("Zuletzt \(last, format: .relative(presentation: .named))").foregroundStyle(.secondary)
                }
            }
            .font(.caption).padding(.horizontal, 14).padding(.vertical, 8).background(.bar)
        }
        .sheet(isPresented: $adding) { AddTaskSheet() }
    }
}

struct AddTaskSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var folder = ""
    @State private var share = ""
    @State private var mode: SyncMode = .twoWay
    @State private var ignore = ".DS_Store, *.tmp, node_modules"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Sync-Aufgabe erstellen").font(.title3.weight(.medium))
            LabeledContent("Ordner auf diesem Mac") {
                HStack {
                    Text(folder.isEmpty ? "Nicht gewählt" : folder).foregroundStyle(folder.isEmpty ? .secondary : .primary)
                        .lineLimit(1).truncationMode(.middle)
                    Button("Wählen…") { choose() }
                }
            }
            Picker("Freigabe auf dem Unraid", selection: $share) {
                Text("Wählen…").tag("")
                ForEach(model.availableShares, id: \.self) { Text($0).tag($0) }
            }
            Picker("Sync-Modus", selection: $mode) {
                ForEach([SyncMode.twoWay, .uploadOnly, .downloadOnly], id: \.self) { Text(modeSymbol($0).text).tag($0) }
            }.pickerStyle(.segmented)
            TextField("Ausschlüsse", text: $ignore).font(.system(.body, design: .monospaced))
            Text("Löschungen landen im Papierkorb. Bei Konflikten bleiben beide Versionen erhalten.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Hinzufügen") {
                    let name = URL(fileURLWithPath: folder).lastPathComponent
                    model.add(SyncTaskConfig(name: name, folder: folder, share: share, mode: mode,
                                             ignore: ignore.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                .disabled(folder.isEmpty || share.isEmpty)
            }
        }
        .padding(20).frame(width: 480)
    }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Wählen"
        if p.runModal() == .OK, let u = p.url { folder = u.path }
    }
}

// MARK: Aktivität

struct ActivityView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Group {
            if model.activity.isEmpty {
                ContentUnavailableView("Noch keine Aktivität", systemImage: "list.bullet.rectangle",
                                       description: Text("Übertragungen und Fehler erscheinen hier."))
            } else {
                List(model.activity) { e in
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: e.isError ? "xmark.octagon.fill" : "circle.fill")
                            .font(.caption2).foregroundStyle(e.isError ? .red : .secondary).frame(width: 14)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(e.text).foregroundStyle(e.isError ? .red : .primary).lineLimit(2)
                            Text(e.task).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(e.date, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Aktivität")
    }
}

// MARK: Konflikte

struct ConflictsView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Group {
            if model.conflicts.isEmpty {
                ContentUnavailableView("Keine Konflikte", systemImage: "checkmark.circle",
                                       description: Text("Wenn eine Datei auf beiden Seiten geändert wurde, bleiben beide Versionen erhalten und erscheinen hier."))
            } else {
                List(model.conflicts) { c in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.title3)
                            VStack(alignment: .leading) {
                                Text(c.original.lastPathComponent).fontWeight(.medium)
                                Text("Auf beiden Seiten geändert · \(c.task)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        HStack(spacing: 10) {
                            version("Unraid-Version", "liegt jetzt am ursprünglichen Ort", c.original.lastPathComponent)
                            version("Mac-Version", "gesichert als Kopie", c.copy?.lastPathComponent ?? "—")
                        }
                        HStack {
                            Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([c.copy ?? c.original]) }
                            Button("Als erledigt markieren") { model.resolve(c) }
                        }
                    }.padding(.vertical, 8)
                }
            }
        }
        .navigationTitle("Konflikte")
    }

    private func version(_ title: String, _ sub: String, _ file: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).fontWeight(.medium)
            Text(sub).font(.caption).foregroundStyle(.secondary)
            Text(file).font(.caption).lineLimit(1).truncationMode(.middle)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
    }
}

// MARK: Einstellungen

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var url = ""
    @State private var invite = ""
    @State private var busy = false
    @AppStorage("interval") private var interval = 60
    @AppStorage("deleteLimit") private var deleteLimit = 50

    var body: some View {
        @Bindable var m = model
        Form {
            Section("Unraid-Server") {
                if model.connected {
                    LabeledContent("Verbunden mit", value: model.serverURL)
                    TextField("Gerätename", text: $m.deviceName)
                    Button("Abmelden", role: .destructive) { model.disconnect() }
                } else {
                    TextField("Adresse", text: $url, prompt: Text("http://tower.local:8080"))
                    SecureField("Einladungscode", text: $invite)
                    TextField("Gerätename", text: $m.deviceName)
                    HStack {
                        Button("Verbinden") {
                            busy = true
                            Task { await model.connect(url: url, invite: invite); busy = false }
                        }
                        .buttonStyle(.borderedProminent).disabled(url.isEmpty || invite.isEmpty || busy)
                        if busy { ProgressView().controlSize(.small) }
                    }
                    if let e = model.lastError { Text(e).foregroundStyle(.red).font(.caption) }
                }
            }
            Section("Synchronisierung") {
                Picker("Abgleich alle", selection: $interval) {
                    Text("30 Sekunden").tag(30); Text("1 Minute").tag(60); Text("5 Minuten").tag(300); Text("15 Minuten").tag(900)
                }
                Stepper("Bei mehr als \(deleteLimit) Löschungen nachfragen", value: $deleteLimit, in: 5...1000, step: 5)
                Toggle("Pausiert", isOn: $m.paused)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Einstellungen")
        .onAppear { url = model.serverURL }
        .onDisappear { model.save() }
    }
}

// MARK: Menüleiste

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.white)
                    .frame(width: 28, height: 28).background(Color.brand, in: RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.overall.text).fontWeight(.medium)
                    if let last = model.status.values.compactMap(\.lastSync).max() {
                        Text("Zuletzt \(last, format: .relative(presentation: .named))").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button { model.paused.toggle() } label: { Image(systemName: model.paused ? "play.fill" : "pause.fill") }
                    .buttonStyle(.borderless).help(model.paused ? "Fortsetzen" : "Pausieren")
            }.padding(12)
            ForEach(model.tasks) { t in
                Divider()
                let s = statusLabel(model.status[t.id])
                HStack(spacing: 10) {
                    Image(systemName: "folder").frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.name)
                        Text(s.text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: s.symbol).foregroundStyle(s.color)
                }.padding(.horizontal, 12).padding(.vertical, 8)
            }
            Divider()
            HStack {
                Button { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) } label: { Label("SyncDrive öffnen", systemImage: "macwindow") }
                Spacer()
                Button { NSApp.terminate(nil) } label: { Text("Beenden") }
            }.buttonStyle(.borderless).padding(12)
        }
        .frame(width: 320)
    }
}
