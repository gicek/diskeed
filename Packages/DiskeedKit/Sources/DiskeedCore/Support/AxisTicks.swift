import Foundation

public enum AxisTicks {
    /// Round values from 0 to the maximum, with at most `count` steps of 1, 2 or 5 times a power of ten.
    public static func values(upTo maximum: Double, count: Int) -> [Double] {
        guard maximum.isFinite, maximum > 0, count > 0 else { return [0] }
        let rough = maximum / Double(count), power = pow(10, floor(log10(rough)))
        let step = [1, 2, 5, 10].map { $0 * power }.first { $0 >= rough * 0.999_999 } ?? power * 10
        return (0...Int(maximum / step + 1e-9)).map { Double($0) * step }
    }
}
