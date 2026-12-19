// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SyncDrive",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SyncCore", targets: ["SyncCore"]),
    ],
    targets: [
        .target(name: "SyncCore"),
        .testTarget(name: "SyncCoreTests", dependencies: ["SyncCore"]),
    ]
)
