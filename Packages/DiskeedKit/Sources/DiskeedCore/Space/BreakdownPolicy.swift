import Foundation

/// Decides when the content of a disk is counted again in the background.
public enum BreakdownPolicy {
    /// A count that was interrupted or failed is not repeated sooner.
    public static let retryInterval: TimeInterval = 1800
    /// A count is repeated after this time, whatever changed.
    public static let maximumAge: TimeInterval = 86400
    /// The used space must change by this much, or by 1% of the disk if that is more.
    public static let notableChange: Int64 = 5_000_000_000
    /// Less space than this needs no explanation.
    public static let notableSize: Int64 = 1_000_000_000

    /// The used space that a scan did not find, such as snapshots and what needs permission. Nil if it is not worth a line.
    public static func uncounted(used: Int64, counted: Int64) -> Int64? {
        used - counted > notableSize ? used - counted : nil
    }

    /// What is known about the last count of a disk.
    public struct Count: Sendable {
        /// The used space at that time.
        public let used: Int64
        public let age: TimeInterval
        /// Counted with access to all folders.
        public let complete: Bool

        public init(used: Int64, age: TimeInterval, complete: Bool) {
            self.used = used
            self.age = age
            self.complete = complete
        }
    }

    /// - Parameters:
    ///   - last: The saved count, if there is one.
    ///   - sinceLastTry: The time since the last attempt in this session.
    ///   - canReadAll: Full Disk Access is granted. A count made without it is repeated once access is there.
    public static func shouldCount(
        used: Int64, total: Int64, last: Count?, sinceLastTry: TimeInterval?, canReadAll: Bool, lowPower: Bool
    ) -> Bool {
        if lowPower { return false }
        if let sinceLastTry, sinceLastTry < retryInterval { return false }
        guard let last else { return true }
        if !last.complete, canReadAll { return true }
        return abs(last.used - used) >= max(notableChange, total / 100) || last.age >= maximumAge
    }
}
