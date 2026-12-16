import DiskeedCore
import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // The overview lists problems only. General notes are on the page of the disk.
        let issues = model.volumes.flatMap { v in
            Diagnosis.volume(v, port: model.port(v), history: model.benchmarks.results).filter {
                $0.level.rawValue >= Finding.Level.warning.rawValue
            }
            .map { Finding($0.level, Fmt.labeled(v.name, $0.title), $0.detail, kind: $0.kind) }
        }
        Page {
            Card(padding: 22) {
                HStack(spacing: 28) {
                    LiveNumbers(rate: model.totalRate).frame(width: 160, alignment: .leading)
                    LiveChart(points: model.totalHistory).frame(height: 150)
                }
            }
            ActiveFinderCopies(records: model.finder.active)
            if !issues.isEmpty { PageSection("Needs Attention") { FindingList(findings: issues) } }
            PageSection("Disks") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14)], spacing: 14) {
                    ForEach(model.volumes) { VolumeCard(volume: $0) }
                }
            }
            PageSection("Active Apps") {
                Card {
                    ProcessList(rows: 6, spacing: 12)
                }
                Text(
                    "Includes only processes of the current user. A system process may carry out a Finder copy, so its progress is shown separately."
                ).font(.caption).foregroundStyle(.tertiary).padding(.horizontal, 4)
            }
        }
        .navigationTitle("Overview")
        .navigationSubtitle("Live throughput of all disks")
    }
}

private struct VolumeCard: View {
    @Environment(AppModel.self) private var model
    @State private var hover = false
    let volume: VolumeInfo

    var body: some View {
        Button {
            model.page = .volume(volume.id)
        } label: {
            Card(padding: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        VolumeIcon(volume: volume, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(volume.name).font(.headline).lineLimit(1)
                            Text(connection).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.callout.weight(.semibold)).foregroundStyle(.tertiary).opacity(
                            hover ? 1 : 0.4)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        StorageBar(volume: volume)
                        HStack {
                            Text("\(Fmt.bytes(volume.available)) available").foregroundStyle(
                                volume.isNearlyFull ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                            Spacer()
                            Text("\(Fmt.bytes(volume.total)) total").foregroundStyle(.secondary)
                        }
                        .font(.callout).monospacedDigit()
                    }
                    // macOS does not count the throughput of network volumes. The line keeps its place, so that the cards line up.
                    RateLine(rate: model.rate(volume) ?? DiskRate(), column: 110)
                        .opacity(volume.kind == .network ? 0 : 1).accessibilityHidden(volume.kind == .network)
                }
            }
            .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.primary.opacity(hover ? 0.04 : 0)) }
            .contentShape(.rect(cornerRadius: 18))
        }
        .buttonStyle(.plain).onHover { hover = $0 }
        .contextMenu { VolumeActions(volume: volume) }
        .accessibilityHint("Opens the details of the disk")
    }

    private var connection: String {
        if let l = volume.link { return Fmt.list([l.title, Fmt.bits(l.bitsPerSecond)]) }
        switch volume.kind {
        case .internalDisk: return String(localized: "Built-in")
        case .network: return Fmt.list([String(localized: "Network"), volume.protocolTitle].filter { !$0.isEmpty })
        default: return volume.protocolTitle
        }
    }
}
