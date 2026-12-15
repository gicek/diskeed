import DiskeedCore
import SwiftUI

/// Icons and app names by path. Asking the system for them reads from the disk, which a view must not do on every update.
@MainActor
enum FileIcons {
    private static var icons: [String: NSImage] = [:]
    private static var names: [String: String] = [:]

    static func icon(_ path: String) -> NSImage {
        if let i = icons[path] { return i }
        if icons.count >= 500 { icons = [:] }
        let i = NSWorkspace.shared.icon(forFile: path)
        icons[path] = i
        return i
    }

    /// The name of an app as Finder shows it.
    static func appName(_ path: String) -> String {
        if let n = names[path] { return n }
        if names.count >= 500 { names = [:] }
        let shown = FileManager.default.displayName(atPath: path)
        let n = shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
        names[path] = n
        return n
    }

    /// Another disk may take the place of an ejected one, with the same path.
    static func reset() { icons = [:]; names = [:] }
}

struct VolumeIcon: View {
    let volume: VolumeInfo; var size: CGFloat = 48
    var body: some View {
        Image(nsImage: FileIcons.icon(volume.path)).resizable().interpolation(.high).frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

extension VolumeInfo {
    var canEject: Bool { (kind == .external || kind == .network || kind == .diskImage) && !isStartup }
    var capacityColor: Color { isNearlyFull ? .orange : .accentColor }
}

struct VolumeActions: View {
    @Environment(AppModel.self) private var model
    let volume: VolumeInfo
    var body: some View {
        Button("Analyze Space", systemImage: "square.grid.3x3.topleft.filled") { model.analyze(volume) }
        Button("Benchmark", systemImage: "gauge.with.dots.needle.67percent") { model.benchmark(volume) }
        Button("Copy Files Here", systemImage: "arrow.right.doc.on.clipboard") { model.copy(to: volume) }
        Divider()
        Button("Open in Finder", systemImage: "folder") { NSWorkspace.shared.open(URL(fileURLWithPath: volume.path)) }
        if volume.canEject { Button("Eject", systemImage: "eject") { model.eject(volume) } }
    }
}

func volumeSymbol(_ v: VolumeInfo) -> String {
    switch v.kind {
    case .internalDisk: "internaldrive"
    case .external: v.protocolName == "SD" ? "sdcard" : "externaldrive"
    case .network: "externaldrive.connected.to.line.below"
    case .diskImage: "opticaldiscdrive"
    }
}
