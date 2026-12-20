// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SyncDrive",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "SyncCore", targets: ["SyncCore"]),
    ],
    targets: [
        .target(name: "SyncCore"),
        .executableTarget(name: "SyncDriveApp", dependencies: ["SyncCore"]),
        // iOS-App; wird für den Simulator mit scripts/make-ios-sim-app.sh zu einem Bundle gepackt
        .executableTarget(name: "SyncDriveiOS", dependencies: ["SyncCore"]),
        .testTarget(name: "SyncCoreTests", dependencies: ["SyncCore"]),
    ]
)
