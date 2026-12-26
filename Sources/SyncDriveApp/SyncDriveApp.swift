import SwiftUI

extension Color {
    static let brand = Color(red: 0x0F / 255, green: 0x6E / 255, blue: 0x56 / 255)
}

/// Damit die Menüleiste weiß, ob gerade „Dateien“ offen ist (Commands beobachten @Observable nicht verlässlich).
@MainActor final class FilesMenuState: ObservableObject {
    static let shared = FilesMenuState()
    @Published var active = false
}

@main
struct SyncDriveApp: App {
    @State private var model = AppModel()
    @ObservedObject private var filesMenu = FilesMenuState.shared

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        // Für Schnappschüsse: SD_APPEARANCE=light oder dark
        if let a = ProcessInfo.processInfo.environment["SD_APPEARANCE"] {
            NSApplication.shared.appearance = NSAppearance(named: a == "light" ? .aqua : .darkAqua)
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        Window("SyncDrive", id: "main") {
            MainView().environment(model).frame(minWidth: 760, minHeight: 460)
        }
        .defaultSize(width: 900, height: 560)
        .commands {
            SidebarCommands()
            CommandGroup(after: .newItem) {
                Button("Neuer Ordner") { model.browser.naming = .init(entry: nil) }
                    .keyboardShortcut("n", modifiers: [.command, .shift]).disabled(!filesMenu.active)
                Button("Hochladen…") { Task { await model.browser.chooseAndUpload() } }
                    .keyboardShortcut("u", modifiers: [.command, .shift]).disabled(!filesMenu.active)
            }
        }

        MenuBarExtra {
            MenuBarView().environment(model)
        } label: {
            Image(systemName: model.overall.symbol)
        }
        .menuBarExtraStyle(.window)
    }
}
