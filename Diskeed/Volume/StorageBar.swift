import DiskeedCore
import SwiftUI

/// A segmented bar with the largest kind on the left.
struct SegmentBar: View {
    let shares: [KindShare], total: Int64; var height: CGFloat = 8
    var body: some View {
        let list = KindShare.merged(shares, of: total)
        GeometryReader { g in
            let gaps = CGFloat(max(0, list.count - 1)) * 1.5
            let used = g.size.width * min(1, Double(list.reduce(0) { $0 + $1.bytes }) / Double(max(1, total)))
            ZStack(alignment: .leading) {
                Rectangle().fill(.quaternary)
                HStack(spacing: 1.5) {
                    ForEach(list) { s in
                        Rectangle().fill(s.kind.color)
                            .frame(width: max(1, (used - gaps) * Double(s.bytes) / Double(max(1, list.reduce(0) { $0 + $1.bytes }))))
                            .help(Text(verbatim: "\(s.kind.title) \(Fmt.bytes(s.bytes))"))
                    }
                }
            }
        }
        .frame(height: height).clipShape(.capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Fmt.list(list.map { "\($0.kind.title) \(Fmt.bytes($0.bytes))" }))
    }
}

struct KindLabel: View {
    let share: KindShare; var showsBytes = false
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(share.kind.color).frame(width: 7, height: 7)
            Text(share.kind.title).lineLimit(1)
            if showsBytes { Spacer(minLength: 4); Text(Fmt.bytes(share.bytes)).foregroundStyle(.secondary).monospacedDigit() }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The used space of a disk. Without an analysis it shows a plain bar of the same height.
struct StorageBar: View {
    @Environment(AppModel.self) private var model
    let volume: VolumeInfo; var height: CGFloat = 8
    /// The number of largest kinds listed below. 0 hides the list.
    var legend = 3
    var body: some View {
        let s = model.breakdown.shares(volume)
        VStack(alignment: .leading, spacing: 5) {
            if let s {
                SegmentBar(shares: s, total: volume.total, height: height)
            } else {
                Meter(fraction: volume.usedFraction, color: volume.capacityColor, height: height)
            }
            if legend > 0 {
                HStack(spacing: 12) {
                    if let s {
                        ForEach(KindShare.merged(s, of: volume.total).prefix(legend)) { KindLabel(share: $0) }
                    } else {
                        Text(status)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var status: String {
        if model.breakdown.running == volume.id { return String(localized: "Analyzing content…") }
        let used = String(localized: "\(Fmt.percent(volume.usedFraction)) used")
        return model.breakdown.needsPermission(volume) ? Fmt.list([used, String(localized: "content not counted")]) : used
    }
}

/// The complete breakdown on the page of a disk.
struct StorageDetail: View {
    @Environment(AppModel.self) private var model
    let volume: VolumeInfo
    var body: some View {
        let b = model.breakdown
        if volume.kind != .network {
            PageSection(
                "Content",
                detail: b.running == volume.id
                    ? String(localized: "Analyzing…") : b.date(volume).map { String(localized: "Counted \(Fmt.timestamp($0))") }
            ) {
                Card {
                    if let s = b.shares(volume) {
                        VStack(alignment: .leading, spacing: 14) {
                            SegmentBar(shares: s, total: volume.used, height: 16)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 28)], alignment: .leading, spacing: 8) {
                                ForEach(s) { KindLabel(share: $0, showsBytes: true) }
                            }
                            .font(.callout)
                            HStack {
                                if !FullDiskAccess.isGranted {
                                    Text(
                                        "Without Full Disk Access, the Trash and other unreadable content count as \((volume.isStartup ? FileKind.system : .other).title)."
                                    ).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if !FullDiskAccess.isGranted { Button("Grant Access…") { FullDiskAccess.openSettings() } }
                                Button("Count Again") { b.start(volume) }.disabled(b.running == volume.id)
                            }
                            .font(.callout)
                            if s.contains(where: { $0.kind == .sidecar && $0.bytes > 1_000_000_000 }) {
                                Text(
                                    "macOS creates “._” files on \(volume.fileSystemName) disks to store tags, download sources and other metadata. Many small files make them take up more space."
                                ).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    } else if b.running == volume.id {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small);
                            Text("Counting in the background. The share of each kind appears when it is done.").foregroundStyle(.secondary)
                        }
                    } else {
                        HStack {
                            Group {
                                if b.needsPermission(volume) {
                                    Text(
                                        "Counting the startup disk automatically needs Full Disk Access. You can also count now. macOS then asks for access to the desktop, documents, downloads and other folders."
                                    )
                                } else {
                                    Text("Not counted yet.")
                                }
                            }
                            .foregroundStyle(.secondary)
                            Spacer()
                            if b.needsPermission(volume) { Button("Grant Access…") { FullDiskAccess.openSettings() } }
                            Button("Count Now") { b.start(volume) }
                        }
                    }
                }
            }
        }
    }
}
