import SwiftUI

/// A 270° gauge.
struct ArcGauge: View {
    let value: Double, maximum: Double, color: Color
    var body: some View {
        let f = maximum > 0 ? min(1, max(0, value / maximum)) : 0
        ZStack {
            arc(1).stroke(.fill.tertiary, style: StrokeStyle(lineWidth: 14, lineCap: .round))
            if f > 0.005 { arc(f).stroke(color.gradient, style: StrokeStyle(lineWidth: 14, lineCap: .round)) }
        }
        .padding(7).animation(.smooth(duration: 0.4), value: f)
    }
    private func arc(_ f: Double) -> some Shape { Circle().trim(from: 0, to: 0.75 * f).rotation(.degrees(135)) }
}
