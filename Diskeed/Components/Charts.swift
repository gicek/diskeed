import DiskeedCore
import SwiftUI

/// One second of throughput in a live chart.
struct RatePoint: Identifiable { let id: Int; let read: Double; let write: Double }

/// A line through points, optionally closed at the bottom to fill the area below it. `x` is the visible range and `top` the highest visible value.
private struct PlotLine: Shape {
    let points: [CGPoint], x: ClosedRange<Double>, top: Double
    var smooth = false, closed = false

    func path(in r: CGRect) -> Path {
        let p = points.map {
            CGPoint(x: r.minX + r.width * ($0.x - x.lowerBound) / (x.upperBound - x.lowerBound), y: r.maxY - r.height * min(1, $0.y / top))
        }
        guard let first = p.first, let last = p.last, p.count > 1 else { return Path() }
        var path = Path()
        path.move(to: first)
        if smooth {
            let slopes = zip(p, p.dropFirst()).map { ($1.y - $0.y) / max(0.001, $1.x - $0.x) }
            // Flat at peaks, so that the curve never goes beyond the measured values.
            func tangent(_ i: Int) -> CGFloat {
                guard i > 0, i < slopes.count, slopes[i - 1] * slopes[i] > 0 else { return 0 }
                return 2 * slopes[i - 1] * slopes[i] / (slopes[i - 1] + slopes[i])
            }
            for i in 1..<p.count {
                let a = p[i - 1], b = p[i], third = (b.x - a.x) / 3
                path.addCurve(
                    to: b, control1: CGPoint(x: a.x + third, y: a.y + tangent(i - 1) * third),
                    control2: CGPoint(x: b.x - third, y: b.y - tangent(i) * third))
            }
        } else {
            path.addLines(p)
        }
        if closed {
            path.addLine(to: CGPoint(x: last.x, y: r.maxY)); path.addLine(to: CGPoint(x: first.x, y: r.maxY)); path.closeSubpath()
        }
        return path
    }
}

/// A line chart for speeds. Drawn with shapes, because Swift Charts and Canvas reserve about 80 MB of graphics memory.
struct RatePlot: View {
    struct Line { let points: [CGPoint], color: Color; var fill = 0.0, smooth = false }
    let lines: [Line], x: ClosedRange<Double>, top: Double
    var ticks = 4
    /// The text below a value of the x axis. Without it, the axis is hidden.
    var label: ((Double) -> String)?
    /// Dashed lines, such as an expected speed.
    var level: Double?, marker: Double?
    var highlight: CGPoint?
    var hover: Binding<Double?>?

    private static let axisWidth: CGFloat = 58

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { g in
                let w = max(1, g.size.width - Self.axisWidth), h = max(1, g.size.height)
                let px = { (v: Double) in w * (v - x.lowerBound) / (x.upperBound - x.lowerBound) }
                let py = { (v: Double) in h - h * min(1, v / top) }
                ZStack(alignment: .topLeading) {
                    ForEach(AxisTicks.values(upTo: top, count: ticks), id: \.self) { v in
                        Rectangle().fill(.quaternary).frame(width: w, height: 1).offset(y: py(v) - 0.5)
                        Text(Fmt.rate(v)).font(.caption2).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
                            .frame(height: 12).offset(x: w + 6, y: min(h - 12, max(0, py(v) - 6)))
                    }
                    ZStack {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                            if l.fill > 0 {
                                LinearGradient(
                                    colors: [l.color.opacity(l.fill), l.color.opacity(0.02)], startPoint: .top, endPoint: .bottom
                                )
                                .clipShape(PlotLine(points: l.points, x: x, top: top, smooth: l.smooth, closed: true))
                            }
                            PlotLine(points: l.points, x: x, top: top, smooth: l.smooth)
                                .stroke(l.color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        }
                    }
                    .frame(width: w, height: h)
                    if let level { dashed(from: CGPoint(x: 0, y: py(level)), to: CGPoint(x: w, y: py(level))) }
                    if let marker { dashed(from: CGPoint(x: px(marker), y: 0), to: CGPoint(x: px(marker), y: h)) }
                    if let p = highlight {
                        Rectangle().fill(.tertiary).frame(width: 1, height: h).offset(x: px(p.x))
                        Circle().fill(lines.first?.color ?? .accentColor).frame(width: 8, height: 8).offset(x: px(p.x) - 4, y: py(p.y) - 4)
                    }
                }
                .contentShape(.rect)
                .onContinuousHover { phase in
                    guard let hover else { return }
                    if case .active(let at) = phase, at.x <= w {
                        hover.wrappedValue = x.lowerBound + at.x / w * (x.upperBound - x.lowerBound)
                    } else {
                        hover.wrappedValue = nil
                    }
                }
            }
            if let label {
                GeometryReader { g in
                    let w = max(1, g.size.width - Self.axisWidth)
                    ForEach(AxisTicks.values(upTo: x.upperBound, count: 6), id: \.self) { v in
                        Text(label(v)).font(.caption2).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                            .offset(x: w * v / x.upperBound)
                    }
                }
                .frame(height: 13)
            }
        }
        .accessibilityElement(children: .ignore)
    }

    private func dashed(from a: CGPoint, to b: CGPoint) -> some View {
        Path {
            $0.move(to: a); $0.addLine(to: b)
        }.stroke(.secondary, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
    }
}

/// Reads and writes of the last 60 seconds.
struct LiveChart: View {
    let points: [RatePoint]
    var body: some View {
        let last = Double(points.last?.id ?? 59)
        let top = max(10e6, (points.map { max($0.read, $0.write) }.max() ?? 0) * 1.15)
        RatePlot(lines: [line(\.read, .read), line(\.write, .write)], x: (last - 59)...last, top: top, ticks: 3)
            .accessibilityLabel("Read and write speed over the last 60 seconds")
    }
    private func line(_ value: KeyPath<RatePoint, Double>, _ color: Color) -> RatePlot.Line {
        .init(points: points.map { CGPoint(x: Double($0.id), y: $0[keyPath: value]) }, color: color, fill: 0.25, smooth: true)
    }
}

/// Two large numbers that double as the legend of the chart.
struct LiveNumbers: View {
    let rate: DiskRate
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            item("Read", rate.read, .read); item("Write", rate.write, .write)
        }
    }
    private func item(_ t: LocalizedStringKey, _ v: Double, _ c: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Circle().fill(c).frame(width: 8, height: 8); Text(t).font(.callout).foregroundStyle(.secondary)
            }
            BigRate(value: v, size: 32)
        }
        .accessibilityElement(children: .combine)
    }
}

struct RateLine: View {
    let rate: DiskRate
    /// Fixed column width, which lines up the numbers of a list.
    var column: CGFloat?
    var body: some View {
        HStack(spacing: 12) {
            item("R", "Read speed", rate.read, .read); item("W", "Write speed", rate.write, .write)
        }
    }
    private func item(_ label: LocalizedStringKey, _ name: LocalizedStringKey, _ v: Double, _ c: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(c).frame(width: 7, height: 7)
            Text(label).font(.callout).foregroundStyle(.secondary).fixedSize()
            Text(Fmt.rate(v)).font(.callout).monospacedDigit().lineLimit(1).fixedSize()
        }
        .frame(width: column, alignment: .leading)
        .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue(Fmt.rate(v))
        .help(name)
    }
}

struct BigRate: View {
    let value: Double; var size: CGFloat = 44
    var body: some View {
        let p = Fmt.rateParts(value)
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(p.value).font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit().contentTransition(.numericText())
            Text(p.unit).font(.system(size: size * 0.4, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
        }
    }
}

/// The phase above the main line of a result card. Symbols differ in height, so the symbol gets a fixed space.
struct PhaseLabel: View {
    let title: String, symbol: String, color: Color
    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol).frame(width: 18, height: 18)
        }
        .font(.headline).foregroundStyle(color)
    }
}

/// The main line of a result card: the rate while the work runs, a sentence afterwards. It always takes the height of the
/// rate, so that the card does not move when one replaces the other.
struct Headline<Content: View>: View {
    var size: CGFloat = 56
    @ViewBuilder let content: Content
    var body: some View {
        // An overlay cannot change the size, whatever it holds.
        BigRate(value: 0, size: size).hidden().frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: Alignment(horizontal: .leading, vertical: .lastTextBaseline)) { content }
    }
}

struct Stat: View {
    let label: LocalizedStringKey, value: String; var note: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            if let note { Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Meter: View {
    let fraction: Double; var color: Color = .accentColor; var height: CGFloat = 8
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color).frame(width: max(fraction > 0 ? height : 0, g.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: height)
    }
}
