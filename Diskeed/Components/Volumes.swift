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

    private static var small: [String: NSImage] = [:]

    /// An icon at the size of a list row. The icons of the system hold sizes up to 1024 points, and a view scales
    /// such an icon down again every time it draws it.
    static func icon(_ path: String, side: CGFloat) -> NSImage {
        let key = "\(Int(side)) \(path)"
        if let i = small[key] { return i }
        if small.count >= 500 { small = [:] }
        let source = icon(path), pixels = Int(side * 2)
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return source }
        // Before the context is created, which takes its scale from this size.
        rep.size = NSSize(width: side, height: side)
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return source }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        small[key] = image
        return image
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
    static func reset() { icons = [:]; small = [:]; names = [:] }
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
