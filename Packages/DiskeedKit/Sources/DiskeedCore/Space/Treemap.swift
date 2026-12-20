import Foundation

public enum Treemap {
    /// Squarified treemap (Bruls et al., 2000). The values must be in descending order.
    public static func squarify(_ values: [Double], _ bounds: CGRect) -> [CGRect] {
        let total = values.reduce(0, +)
        guard total > 0, bounds.width > 0, bounds.height > 0 else { return [] }
        let areas = values.map { $0 / total * bounds.width * bounds.height }
        var out: [CGRect] = [], rest = bounds, i = 0
        while i < areas.count {
            let side = min(rest.width, rest.height)
            guard side > 0 else {
                out.append(contentsOf: repeatElement(CGRect(origin: rest.origin, size: .zero), count: areas.count - i))
                break
            }
            /// The worst aspect ratio in a row with the given sum, largest and smallest area.
            func worst(_ sum: Double, _ high: Double, _ low: Double) -> Double {
                max(side * side * high / (sum * sum), sum * sum / (side * side * low))
            }
            var end = i + 1, sum = areas[i]
            while end < areas.count, worst(sum + areas[end], areas[i], areas[end]) <= worst(sum, areas[i], areas[end - 1]) {
                sum += areas[end]
                end += 1
            }
            let thickness = sum / side, wide = rest.width >= rest.height
            var position = wide ? rest.minY : rest.minX
            for k in i..<end {
                let length = areas[k] / thickness
                out.append(
                    wide
                        ? CGRect(x: rest.minX, y: position, width: thickness, height: length)
                        : CGRect(x: position, y: rest.minY, width: length, height: thickness))
                position += length
            }
            rest =
                wide
                ? CGRect(x: rest.minX + thickness, y: rest.minY, width: max(0, rest.width - thickness), height: rest.height)
                : CGRect(x: rest.minX, y: rest.minY + thickness, width: rest.width, height: max(0, rest.height - thickness))
            i = end
        }
        return out
    }
}
