import DiskeedCore
import SwiftUI

struct VolumeIcon: View {
    let volume: VolumeInfo; var size: CGFloat = 48
    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: volume.path)).resizable().interpolation(.high).frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

extension VolumeInfo {
    var canEject: Bool { (kind == .external || kind == .network || kind == .diskImage) && !isStartup }
    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
    var capacityColor: Color { usedFraction > 0.9 ? .orange : .accentColor }
    var connectionText: String {
        let l = link.map { "\($0.title) · \(Fmt.bits($0.bitsPerSecond))" }
        return l
            ?? (kind == .internalDisk
                ? String(localized: "Built-in") : kind == .network ? String(localized: "Network · \(protocolTitle)") : protocolTitle)
    }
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
