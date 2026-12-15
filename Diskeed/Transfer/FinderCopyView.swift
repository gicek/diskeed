import DiskeedCore
import SwiftUI

let finderIcon = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")

/// Compact progress for the overview, the disk pages and the menu bar.
struct FinderCopyRow: View {
    let record: FinderRecord
    var body: some View {
        let c = record.copy
        HStack(spacing: 12) {
            Image(nsImage: finderIcon).resizable().frame(width: 32, height: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(c.title).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 12)
                    Text(c.isPreparing ? String(localized: "Preparing") : Fmt.rate(c.rate)).font(.callout.weight(.medium)).monospacedDigit()
                        .fixedSize()
                }
                Meter(fraction: record.fraction, height: 6)
                HStack {
                    Text(record.route).lineLimit(1)
                    Spacer(minLength: 12)
                    Text(progress(c)).monospacedDigit().fixedSize()
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
    private func progress(_ c: FinderCopy) -> String {
        guard !c.isPreparing else { return "" }
        let p = Fmt.percent(record.fraction)
        return c.remaining(record.estimate).map { Fmt.list([p, String(localized: "about \(Fmt.duration($0)) left")]) } ?? p
    }
}

/// The running copies on the overview and the disk pages. A click opens the analysis.
struct ActiveFinderCopies: View {
    @Environment(AppModel.self) private var model
    let records: [FinderRecord]
    var body: some View {
        if !records.isEmpty {
            PageSection("Copying in Finder") {
                ForEach(records) { r in
                    Button {
                        model.showTransfer(.finder)
                    } label: {
                        Card { FinderCopyRow(record: r) }.contentShape(.rect(cornerRadius: 18))
                    }
                    .buttonStyle(.plain).help("Show the analysis")
                }
            }
        }
    }
}

/// Everything about one copy: progress, diagnosis, chart and file sizes.
struct FinderCopyDetail: View {
    let record: FinderRecord; var showsTitle = true
    var body: some View {
        let c = record.copy
        VStack(alignment: .leading, spacing: 14) {
            Card(padding: 24) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .lastTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            if showsTitle {
                                Label {
                                    Text(c.title).lineLimit(1).truncationMode(.middle)
                                } icon: {
                                    Image(nsImage: finderIcon).resizable().frame(width: 20, height: 20)
                                }.font(.headline)
                            }
                            BigRate(value: c.isActive ? c.rate : c.averageRate, size: 56)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            if c.isActive {
                                Text(c.isPreparing ? String(localized: "Preparing") : Fmt.percent(record.fraction)).font(
                                    .title.weight(.semibold)
                                ).monospacedDigit()
                                Text(c.remaining(record.estimate).map { String(localized: "about \(Fmt.duration($0)) left") } ?? " ")
                                    .foregroundStyle(.secondary).monospacedDigit()
                            } else {
                                Text("Average Speed").foregroundStyle(.secondary)
                            }
                        }
                        .fixedSize()
                    }
                    Meter(
                        fraction: record.fraction, color: c.state == .finished ? .green : c.state == .stopped ? .secondary : .accentColor,
                        height: 10)
                    HStack {
                        Text(c.isActive ? (c.currentFile.isEmpty ? " " : c.currentFile) : c.state.title).lineLimit(1).truncationMode(
                            .middle)
                        Spacer(minLength: 20)
                        Text(record.route).lineLimit(1).fixedSize()
                    }
                    .font(.callout).foregroundStyle(.secondary)
                    Divider()
                    HStack(alignment: .top) {
                        Stat(label: "Data", value: Fmt.bytes(c.bytesDone), note: String(localized: "of \(Fmt.bytes(c.bytesTotal))"))
                        Stat(
                            label: "Items", value: Fmt.count(c.itemsDone),
                            note: String(localized: "of \(Fmt.count(c.itemsTotal)), including folders"))
                        Stat(
                            label: "Elapsed", value: Fmt.duration(c.elapsed),
                            note: c.bytesBefore > 0
                                ? String(localized: "Joined while it was running") : String(localized: "Peak \(Fmt.rate(c.peakRate))"))
                        if let l = record.ceiling, l > 0 {
                            Stat(
                                label: "Link Usage", value: Fmt.percent((c.isActive ? c.rate : c.averageRate) / l),
                                note: String(localized: "\(record.linkName.map(LinkInfo.displayName) ?? ""), limit \(Fmt.rate(l))"))
                        } else {
                            Stat(
                                label: "Average File", value: Fmt.bytes(c.averageSize),
                                note: c.isActive && c.itemsPerSecond >= 1
                                    ? String(localized: "\(Int(c.itemsPerSecond)) items per second") : nil)
                        }
                    }
                }
            }
            if !record.findings.isEmpty { FindingList(findings: record.findings) }
            if c.samples.count > 4 { Card { SpeedChart(samples: c.samples, estimate: nil) } }
            if c.state != .stopped, c.histogram.totalCount > 1, let e = record.estimate, e.seconds > 0 {
                Card(padding: 20) { StructureChart(histogram: c.histogram, seconds: e.bucketSeconds, predicted: true) }
            }
        }
    }
}

/// The Finder Copies tab of the Transfer page.
struct FinderCopiesView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if model.finder.active.isEmpty, model.finder.history.isEmpty {
            ContentUnavailableView {
                Label {
                    Text("No Finder Copies")
                } icon: {
                    Image(nsImage: finderIcon).resizable().frame(width: 64, height: 64)
                }
            } description: {
                Text("Copy files in Finder, and their progress and speed analysis appear here.")
            }
        } else {
            Page(maxWidth: 900) {
                ForEach(model.finder.active) { r in PageSection("Copying") { FinderCopyDetail(record: r) } }
                FinderHistory()
            }
        }
    }
}

/// The history. A click expands an entry.
private struct FinderHistory: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let list = model.finder.history
        if !list.isEmpty {
            PageSection("Recent Copies") {
                // The details follow the row they belong to.
                let i = list.firstIndex { $0.id == model.finder.opened }
                group(Array(list[...(i ?? list.count - 1)]))
                if let i {
                    FinderCopyDetail(record: list[i], showsTitle: false)
                    if i + 1 < list.count { group(Array(list[(i + 1)...])) }
                }
            }
        }
    }

    private func group(_ rows: [FinderRecord]) -> some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                ForEach(rows) { r in
                    if r.id != rows[0].id { Divider().padding(.horizontal, 18) }
                    row(r)
                }
            }
        }
    }

    private func row(_ r: FinderRecord) -> some View {
        Button {
            withAnimation(.smooth(duration: 0.25)) { model.finder.opened = model.finder.opened == r.id ? nil : r.id }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: r.copy.state == .finished ? "checkmark.circle.fill" : "slash.circle").foregroundStyle(
                    r.copy.state == .finished ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary)
                )
                .accessibilityLabel(r.copy.state.title)
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.copy.title).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: "\(r.route) · \(Fmt.timestamp(r.copy.started))").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(Fmt.rate(r.copy.averageRate))
                    Text(Fmt.list([Fmt.bytes(r.copy.bytesDone), Fmt.duration(r.copy.elapsed)])).font(.callout).foregroundStyle(.secondary)
                }
                .monospacedDigit().fixedSize()
                Image(systemName: "chevron.down").font(.callout.weight(.semibold)).foregroundStyle(.tertiary).rotationEffect(
                    .degrees(model.finder.opened == r.id ? 180 : 0))
            }
            .padding(.horizontal, 18).padding(.vertical, 10).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.open(URL(fileURLWithPath: r.copy.destination)) }
            Button("Remove from History", systemImage: "trash") { model.finder.remove(r.id) }
            Button("Clear History", systemImage: "trash.slash") { model.finder.clearHistory() }
        }
    }
}
