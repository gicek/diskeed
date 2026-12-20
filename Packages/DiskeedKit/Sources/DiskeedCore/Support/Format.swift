import Foundation

/// Looks up a text of this package in its string catalog.
func localized(_ text: String.LocalizationValue) -> String { String(localized: text, bundle: .module) }

public enum Fmt {
    /// Decimal units, as in Finder.
    public static func bytes(_ value: Int64) -> String {
        let parts = bytesParts(value)
        return parts.value + " " + parts.unit
    }

    /// The number and the unit, for a display that sets them in different sizes.
    public static func bytesParts(_ value: Int64) -> (value: String, unit: String) {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var amount = Double(abs(value)), unit = 0
        while amount >= 999.5, unit < units.count - 1 {
            amount /= 1000
            unit += 1
        }
        let number = unit == 0 ? String(Int(amount)) : decimal(amount, amount < 10 ? 2 : amount < 100 ? 1 : 0)
        return ((value < 0 ? "-" : "") + number, units[unit])
    }

    /// The allocation unit of a file system. These are powers of two, so 4096 is 4 KB here.
    public static func blockSize(_ bytes: Int) -> String {
        let units = ["B", "KB", "MB"]
        var amount = max(0, bytes), unit = 0
        while amount >= 1024, amount % 1024 == 0, unit < units.count - 1 {
            amount /= 1024
            unit += 1
        }
        return count(amount) + " " + units[unit]
    }

    public static func rate(_ bytesPerSecond: Double) -> String {
        let parts = rateParts(bytesPerSecond)
        return parts.value + " " + parts.unit
    }

    public static func rateParts(_ bytesPerSecond: Double) -> (value: String, unit: String) {
        let v = bytesPerSecond
        guard v.isFinite, v >= 500 else { return ("0", "KB/s") }
        if v < 999_500 { return (decimal(v / 1e3, 0), "KB/s") }
        if v < 999.5e6 { return (decimal(v / 1e6, v < 99.95e6 ? 1 : 0), "MB/s") }
        return (decimal(v / 1e9, 2), "GB/s")
    }

    /// A rate that never goes below MB/s, for places where a changing unit would catch the eye.
    public static func steadyRate(_ bytesPerSecond: Double) -> String {
        let mega = max(0, bytesPerSecond.isFinite ? bytesPerSecond : 0) / 1e6
        if mega >= 999.5 { return decimal(mega / 1000, 1) + " GB/s" }
        return mega < 0.05 ? "0 MB/s" : decimal(mega, mega < 9.95 ? 1 : 0) + " MB/s"
    }

    public static func bits(_ bitsPerSecond: Double) -> String {
        guard bitsPerSecond >= 1e9 else { return String(Int(bitsPerSecond / 1e6)) + " Mbps" }
        let giga = bitsPerSecond / 1e9
        return (giga == giga.rounded() ? String(Int(giga)) : decimal(giga, 1)) + " Gbps"
    }

    public static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        if seconds < 1 { return localized("less than 1 s") }
        let t = Int(seconds.rounded())
        if t < 60 { return localized("\(t) s") }
        if t < 3600 { return localized("\(t / 60) min \(t % 60) s") }
        return localized("\(t / 3600) h \(t % 3600 / 60) min")
    }

    /// An estimated duration. A value that does not come from a benchmark is labeled.
    public static func estimate(_ estimate: TransferEstimate) -> String {
        let time = duration(estimate.seconds)
        let text = estimate.seconds < 1 ? time : localized("about \(time)")
        return estimate.measured ? text : labeledEstimate(text)
    }

    public static func labeledEstimate(_ text: String) -> String { localized("\(text) (estimate)") }

    /// A number with a fixed count of decimals, written as in the region of the user. Every number with decimals goes through here.
    public static func decimal(_ value: Double, _ places: Int) -> String {
        value.formatted(.number.precision(.fractionLength(places)).grouping(.never))
    }

    /// A measured value with as many digits as it has, up to `digits`.
    static func significant(_ value: Double, _ digits: Int) -> String {
        value.formatted(.number.precision(.significantDigits(1...digits)).grouping(.never))
    }

    public static func count(_ n: Int) -> String { n.formatted(.number.grouping(.automatic)) }

    public static func percent(_ fraction: Double) -> String { fraction.formatted(.percent.precision(.fractionLength(0))) }

    /// How many times as much, such as "2.4" or "12". From 10, the decimal says nothing.
    public static func factor(_ ratio: Double) -> String {
        guard ratio.isFinite, ratio > 0 else { return "—" }
        return ratio < 9.95 ? decimal(ratio, 1) : count(Int(ratio.rounded()))
    }

    /// A part of a whole. Small parts do not turn into 0%.
    public static func share(_ fraction: Double) -> String {
        fraction > 0 && fraction < 0.01 ? "<" + percent(0.01) : percent(min(1, fraction))
    }

    /// Month, day and time.
    public static func timestamp(_ date: Date) -> String { date.formatted(.dateTime.month().day().hour().minute()) }

    /// A text that belongs to a name, with the colon of the language.
    public static func labeled(_ name: String, _ text: String) -> String { localized("\(name): \(text)") }

    /// Joins short facts with the comma of the language.
    public static func list(_ parts: [String]) -> String {
        parts.joined(separator: String(localized: "list separator", defaultValue: ", ", bundle: .module))
    }

    /// Joins complete sentences.
    static func sentences(_ parts: [String]) -> String {
        parts.joined(separator: String(localized: "sentence separator", defaultValue: " ", bundle: .module))
    }
}
