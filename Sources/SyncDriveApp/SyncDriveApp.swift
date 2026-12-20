import SwiftUI

extension Color {
    static let brand = Color(red: 0x0F / 255, green: 0x6E / 255, blue: 0x56 / 255)
}

@main
struct SyncDriveApp: App {
    @State private var model = AppModel()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        Window("SyncDrive", id: "main") {
            MainView().environment(model).frame(minWidth: 760, minHeight: 460)
        }
        .defaultSize(width: 900, height: 560)

        MenuBarExtra {
            MenuBarView().environment(model)
        } label: {
            Image(systemName: model.overall.symbol)
        }
        .menuBarExtraStyle(.window)
    }
}
