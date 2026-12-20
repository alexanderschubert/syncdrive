#if os(iOS)
import SwiftUI
import SyncCore

@main
struct SyncDriveiOSApp: App {
    @State private var model = IOSModel()
    var body: some Scene {
        WindowGroup {
            RootView().environment(model).tint(Color(red: 0x0F / 255, green: 0x6E / 255, blue: 0x56 / 255))
        }
    }
}
#else
@main enum SyncDriveiOSStub { static func main() { print("SyncDriveiOS läuft nur auf iOS.") } }
#endif
