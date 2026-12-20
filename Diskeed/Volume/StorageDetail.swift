import DiskeedCore
import SwiftUI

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
                            if s.contains(where: { $0.kind == .sidecar && $0.bytes > BreakdownPolicy.notableSize }) {
                                Text(
                                    "macOS creates “._” files on \(volume.fileSystemName) disks to store tags, download sources and other metadata. Many small files make them take up more space."
                                ).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    } else if b.running == volume.id {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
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
