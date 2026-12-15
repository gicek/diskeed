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
                            .help(Fmt.labeled(s.kind.title, Fmt.bytes(s.bytes)))
                    }
                }
            }
        }
        .frame(height: height).clipShape(.capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Fmt.list(list.map { Fmt.labeled($0.kind.title, Fmt.bytes($0.bytes)) }))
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
