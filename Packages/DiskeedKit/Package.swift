// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DiskeedKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        // Disks, ports, copying, scanning and diagnosis. No interface.
        .library(name: "DiskeedCore", targets: ["DiskeedCore"])
    ],
    targets: [
        // A warning fails the build, as in the targets of the app (project.yml).
        .target(name: "DriveHealth"),
        .target(
            name: "DiskeedCore", dependencies: ["DriveHealth"], resources: [.process("Resources")],
            swiftSettings: [.treatAllWarnings(as: .error)]),
        .testTarget(
            name: "DiskeedCoreTests", dependencies: ["DiskeedCore", "DriveHealth"], swiftSettings: [.treatAllWarnings(as: .error)]),
    ]
)
