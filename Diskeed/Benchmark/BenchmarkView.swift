import DiskeedCore
import SwiftUI

struct BenchmarkView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var b = model.bench
        let volume = model.volumes.first { $0.id == b.volumeID } ?? model.volumes.first
        let result = volume.flatMap(model.benchmarks.latest)
        let shown = b.isRunning ? b.progress?.partial : result
        Page(maxWidth: 900) {
            if let e = b.error { FindingList(findings: [Finding(.warning, String(localized: "The benchmark did not finish"), e)]) }
            Card(padding: 24) {
                VStack(spacing: 18) {
                    HStack(spacing: 24) {
                        gauge("Read", .seqRead, value(shown?.seqRead, b, .seqRead), .read, volume, active: b.progress?.stage == .seqRead)
                        gauge(
                            "Write", .seqWrite, value(shown?.seqWrite, b, .seqWrite), .write, volume, active: b.progress?.stage == .seqWrite
                        )
                    }
                    if b.isRunning {
                        VStack(spacing: 8) {
                            ProgressView(value: overall(b.progress))
                            Text("Testing: \(b.progress?.stage.title ?? String(localized: "Preparing"))").font(.callout).foregroundStyle(
                                .secondary)
                        }
                        .frame(maxWidth: 420)
                    } else if result == nil {
                        Text("The benchmark writes temporary files and removes them afterwards. Avoid using the disk while it runs.").font(
                            .callout
                        ).foregroundStyle(.secondary)
                    } else if let l = volume?.link {
                        Text("\(l.title): theoretical limit \(Fmt.rate(l.ceiling))").font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            if let r = shown, r.randRead1 > 0 || r.smallFilesPerSecond > 0 {
                PageSection("Random Access and Small Files") {
                    Card {
                        HStack {
                            Stat(
                                label: "Random Read 4K", value: iops(r.randReadQ),
                                note: String(localized: "Queue depth 1: \(iops(r.randRead1))"))
                            Stat(
                                label: "Random Write 4K", value: iops(r.randWriteQ),
                                note: String(localized: "Queue depth 1: \(iops(r.randWrite1))"))
                            Stat(label: "Small File Writes", value: filesPerSecond(r), note: String(localized: "16 KB each"))
                            Stat(
                                label: "Overhead per File",
                                value: r.createOverhead > 0
                                    ? String(localized: "\(String(format: "%.2f", r.createOverhead * 1000)) ms") : "—",
                                note: String(localized: "Adds up with many small files"))
                        }
                    }
                }
            }
            let curve = shown?.sustained ?? []
            if curve.count > 2 { PageSection("Sustained Write") { Card { SustainedChart(rates: curve, cliff: CacheCliff(curve)) } } }
            if !model.benchmarks.results.isEmpty { PageSection("History") { history } }
        }
        .navigationTitle("Benchmark")
        .navigationSubtitle(volume?.name ?? "")
        .toolbar {
            ToolbarItem {
                Picker("Disk", selection: Binding(get: { volume?.id ?? "" }, set: { b.volumeID = $0 })) {
                    ForEach(model.volumes) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.menu).disabled(b.isRunning).help("Choose a disk")
            }
            ToolbarItem {
                Menu("Options", systemImage: "slider.horizontal.3") {
                    Picker("Test Size", selection: $b.sizeGB) { ForEach([1, 2, 5], id: \.self) { Text("\($0) GB").tag($0) } }.pickerStyle(
                        .inline)
                    Picker("Sustained Write (finds the speed once the cache is full)", selection: $b.sustainedGB) {
                        Text("Off").tag(0); ForEach([10, 30, 60, 100], id: \.self) { Text("\($0) GB").tag($0) }
                    }.pickerStyle(.inline)
                }
                .disabled(b.isRunning).help("Test options")
            }
            ToolbarSpacer(.fixed)
            ToolbarItem {
                if b.isRunning {
                    Button("Stop", systemImage: "stop.fill") { b.cancel() }.labelStyle(.titleAndIcon)
                } else {
                    Button("Start Benchmark", systemImage: "play.fill") { if let v = volume { b.start(v) } }
                        .labelStyle(.titleAndIcon).buttonStyle(.glassProminent).disabled(volume == nil || model.isCopying)
                        .help(model.isCopying ? "Wait until the running copy is finished. It would distort the result." : "Start Benchmark")
                }
            }
        }
    }

    private func value(_ final: Double?, _ b: BenchModel, _ s: BenchmarkStage) -> Double {
        if b.isRunning, b.progress?.stage == s { return b.progress?.rate ?? 0 }
        return final ?? 0
    }
    private func overall(_ p: BenchmarkProgress?) -> Double {
        guard let p else { return 0 }
        let stages = BenchmarkStage.allCases.filter { $0 != .sustained || model.bench.sustainedGB > 0 }
        return (Double(stages.firstIndex(of: p.stage) ?? 0) + p.fraction) / Double(stages.count)
    }
    private func filesPerSecond(_ r: BenchmarkResult) -> String {
        r.smallFilesPerSecond > 0 ? String(localized: "\(Int(r.smallFilesPerSecond)) files/s") : "—"
    }
    private func iops(_ v: Double) -> String { v > 0 ? "\(Fmt.count(Int(v))) IOPS" : "—" }

    private func gauge(
        _ title: LocalizedStringKey, _ stage: BenchmarkStage, _ v: Double, _ color: Color, _ volume: VolumeInfo?, active: Bool
    ) -> some View {
        // The built-in disk has no published limit, so use a round scale that is not below the result.
        let top = volume?.link?.ceiling ?? max(15e9, (v / 5e9).rounded(.up) * 5e9)
        return ZStack {
            ArcGauge(value: v, maximum: top, color: color)
            VStack(spacing: 2) {
                Text(title).font(.headline).foregroundStyle(active ? AnyShapeStyle(color) : AnyShapeStyle(.secondary))
                if v > 0 {
                    let p = Fmt.rateParts(v)
                    Text(p.value).font(.system(size: 50, weight: .semibold, design: .rounded)).monospacedDigit().contentTransition(
                        .numericText())
                    Text(p.unit).font(.title3).foregroundStyle(.secondary)
                } else {
                    Text(verbatim: "—").font(.system(size: 50, weight: .light, design: .rounded)).foregroundStyle(.tertiary)
                }
            }
            if v > 0, volume?.link != nil {
                VStack {
                    Spacer(); Text(Fmt.percent(v / top)).font(.callout.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .frame(width: 230, height: 230).frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore).accessibilityLabel(stage.title).accessibilityValue(
            v > 0 ? Fmt.rate(v) : String(localized: "Not tested"))
    }

    private var history: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                    GridRow {
                        Text("Time"); Text("Disk"); Text("Connection")
                        Text("Read").gridColumnAlignment(.trailing); Text("Write").gridColumnAlignment(.trailing)
                        Text("Small Files").gridColumnAlignment(.trailing); Text(verbatim: "")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    ForEach(model.benchmarks.results.suffix(12).reversed()) { r in
                        Divider()
                        GridRow {
                            Text(Fmt.timestamp(r.date)).foregroundStyle(.secondary)
                            Text(r.volumeName).lineLimit(1)
                            Text(LinkInfo.displayName(r.linkName)).foregroundStyle(.secondary).lineLimit(1)
                            Text(Fmt.rate(r.seqRead)); Text(Fmt.rate(r.seqWrite)); Text(filesPerSecond(r))
                            Button {
                                model.benchmarks.remove(r.id)
                            } label: {
                                Image(systemName: "xmark")
                            }.buttonStyle(.plain).foregroundStyle(.tertiary).accessibilityLabel("Delete this result")
                        }
                        .font(.callout).monospacedDigit()
                    }
                }
            }
        }
    }
}

private struct SustainedChart: View {
    let rates: [Double], cliff: CacheCliff?
    @State private var hover: Double?
    var body: some View {
        // Written data on the x axis says more about the cache size than time does.
        var sum = 0.0
        let pts: [(x: Double, y: Double)] = rates.map {
            sum += $0 * BenchmarkResult.sustainedInterval; return (sum / 1e9, $0)
        }
        let near = hover.flatMap { h in pts.min { abs($0.x - h) < abs($1.x - h) } }
        return VStack(alignment: .leading, spacing: 10) {
            Text(
                near.map { String(localized: "After \(String(format: "%.1f", $0.x)) GB written: \(Fmt.rate($0.y))") }
                    ?? String(localized: "Move the pointer over the chart to see the speed")
            ).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            RatePlot(
                lines: [.init(points: pts.map { CGPoint(x: $0.x, y: $0.y) }, color: .write)], x: 0...max(1, pts.last?.x ?? 1),
                top: max(1e6, pts.map(\.y).max() ?? 0) * 1.1, label: { "\(Int($0)) GB" }, marker: cliff.map { $0.bytes / 1e9 },
                highlight: near.map { CGPoint(x: $0.x, y: $0.y) }, hover: $hover
            )
            .accessibilityLabel("Sustained Write")
            .frame(height: 190)
            if let c = cliff {
                FindingRow(
                    finding: Finding(
                        .info, String(localized: "The fast cache holds about \(Fmt.bytes(Int64(c.bytes)))"),
                        String(
                            localized:
                                "Once it is full, the speed drops from \(Fmt.rate(c.before)) to \(Fmt.rate(c.after)). The rest of a larger copy runs at the lower speed."
                        )))
            } else {
                Text("No clear slowdown within the tested amount.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
