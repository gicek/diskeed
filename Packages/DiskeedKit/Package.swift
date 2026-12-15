// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DiskeedKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [
        // Disks, ports, copying, scanning and diagnosis. No interface.
        .library(name: "DiskeedCore", targets: ["DiskeedCore"])
    ],
    targets: [
        .target(name: "DiskeedCore", resources: [.process("Resources")]),
        .testTarget(name: "DiskeedCoreTests", dependencies: ["DiskeedCore"]),
    ]
)
