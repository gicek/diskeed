import DiskeedCore
import SwiftUI

/// Shows the share of data next to the share of time for each file size, which reveals the files that slow a copy down.
struct StructureChart: View {
    let histogram: SizeHistogram, seconds: [Double], predicted: Bool
    var body: some View {
        let bytes = max(1, Double(histogram.totalBytes)), time = max(1e-9, seconds.reduce(0, +))
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer()
                legend("Share of data", .read); legend(predicted ? "Expected share of time" : "Actual share of time", .write)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                ForEach(0..<5, id: \.self) { i in
                    if histogram.counts[i] > 0 {
                        GridRow {
                            Text(SizeHistogram.labels[i]).font(.callout).fixedSize()
                            Text("\(histogram.counts[i]) files").font(.callout).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                                .gridColumnAlignment(.trailing)
                            VStack(spacing: 2) {
                                bar(Double(histogram.bytes[i]) / bytes, .read)
                                bar(seconds[i] / time, .write)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
    private func legend(_ t: LocalizedStringKey, _ c: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 10, height: 10); Text(t).font(.caption).foregroundStyle(.secondary)
        }
    }
    private func bar(_ f: Double, _ c: Color) -> some View {
        HStack(spacing: 8) {
            GeometryReader { g in
                UnevenRoundedRectangle(bottomTrailingRadius: 3, topTrailingRadius: 3).fill(c).frame(width: max(2, g.size.width * f))
            }
            .frame(height: 9)
            Text(Fmt.share(f)).font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
        }
    }
}

struct SpeedChart: View {
    let samples: [TransferSample], estimate: TransferEstimate?
    @State private var hover: Double?

    var body: some View {
        let near = hover.flatMap { h in samples.min { abs($0.time - h) < abs($1.time - h) } }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(
                    near.map {
                        String(localized: "At \(Fmt.duration($0.time)): \(Fmt.rate($0.rate)), \(Int($0.filesPerSecond)) files per second")
                    } ?? String(localized: "Move the pointer over the chart to see the speed")
                )
                Spacer()
                if let e = estimate { Text("Expected average: \(Fmt.rate(e.expectedRate))") }
            }
            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            let top = max(1e6, samples.map(\.rate).max() ?? 0, estimate?.expectedRate ?? 0) * 1.1
            RatePlot(
                lines: [.init(points: samples.map { CGPoint(x: $0.time, y: $0.rate) }, color: .write, fill: 0.28)],
                x: 0...max(1, samples.last?.time ?? 1), top: top, label: { String(localized: "\(Int($0)) s") },
                level: estimate?.expectedRate, highlight: near.map { CGPoint(x: $0.time, y: $0.rate) }, hover: $hover
            )
            .frame(height: 200)
            .accessibilityLabel("Transfer speed over time")
        }
    }
}
