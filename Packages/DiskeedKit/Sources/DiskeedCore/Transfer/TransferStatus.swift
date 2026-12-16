import Foundation

public struct TransferSample: Codable, Sendable, Identifiable, Hashable {
    public let time: Double
    public let rate: Double
    public let filesPerSecond: Double
    public var id: Double { time }
}

extension [TransferSample] {
    /// Half as many samples, each the average of two. This limits the chart of a long copy and keeps its totals.
    func halved() -> [TransferSample] {
        var out = stride(from: 0, to: count - 1, by: 2).map { i in
            let a = self[i], b = self[i + 1]
            return TransferSample(time: b.time, rate: (a.rate + b.rate) / 2, filesPerSecond: (a.filesPerSecond + b.filesPerSecond) / 2)
        }
        if count % 2 == 1, let last { out.append(last) }
        return out
    }
}

public struct TransferStatus: Sendable {
    public enum Phase: Sendable {
        case preparing, copying, flushing, verifying, finished, cancelled, failed

        public var title: String {
            switch self {
            case .preparing: localized("Creating folders")
            case .copying: localized("Copying")
            case .flushing: localized("Writing to the disk")
            case .verifying: localized("Verifying")
            case .finished: localized("Finished")
            case .cancelled: localized("Canceled")
            case .failed: localized("Failed")
            }
        }
    }
    public init() {}

    public var phase = Phase.copying
    public var paused = false
    public var bytesDone: Int64 = 0
    public var bytesTotal: Int64 = 0
    public var filesDone = 0
    public var filesTotal = 0
    public var skipped = 0
    public var cloned = 0
    /// Nothing was written and every copy is a clone. Speeds and expected times say nothing about such a copy.
    public var isCloneOnly: Bool { written == 0 && cloned > 0 }
    /// Files that the server of a network volume copied by itself. Their bytes count as written.
    public var copiedOnServer = 0
    public var verified = 0
    public var verifyBytes: Int64 = 0
    /// Bytes written, without skipped and cloned files.
    public var written: Int64 = 0
    /// Bytes of large files that an interrupted copy had written and that this one kept.
    public var resumed: Int64 = 0
    public var currentFile = ""
    public var currentSize: Int64 = 0
    public var elapsed = 0.0
    /// Duration of the copy without verification.
    public var copyElapsed = 0.0
    public var rate = 0.0
    public var samples: [TransferSample] = []
    public var readSeconds = 0.0, writeSeconds = 0.0
    public var bucketSeconds = [Double](repeating: 0, count: 5)
    public var failures: [String] = []
    public var metadataWarnings = 0
    public var fatal: String?

    public var averageRate: Double { copyElapsed > 0 ? Double(written) / copyElapsed : 0 }
    public var isActive: Bool { [.preparing, .copying, .flushing, .verifying].contains(phase) }

    private var filesLeft: Int { max(0, filesTotal - filesDone) }
    private var bytesLeft: Int64 { max(0, bytesTotal - bytesDone) }

    /// Progress by expected time. By data, it would stay near the end while a last batch of small files is copied.
    public func fraction(_ estimate: TransferEstimate?) -> Double {
        if phase == .verifying { return written + resumed > 0 ? min(1, Double(verifyBytes) / Double(written + resumed)) : 1 }
        if isActive, let e = estimate, e.seconds > 0 {
            return min(phase == .flushing ? 1 : 0.99, max(0, 1 - e.seconds(bytes: bytesLeft, files: filesLeft) / e.seconds))
        }
        if bytesTotal > 0 { return Double(bytesDone) / Double(bytesTotal) }
        return filesTotal > 0 ? Double(filesDone) / Double(filesTotal) : 0
    }

    /// Remaining time: the expected time for the rest, corrected by how the copy has performed so far.
    public func remaining(_ estimate: TransferEstimate?) -> Double? {
        guard let e = estimate, phase == .copying, copyElapsed > 2, e.seconds > 0 else { return nil }
        // Large files come last, and only the bandwidth matters for them.
        if currentSize >= CopyEngine.pooledLimit, rate > 0 { return Double(bytesLeft) / rate }
        let left = e.seconds(bytes: bytesLeft, files: filesLeft), done = e.seconds - left
        guard done > 0.5 else { return nil }
        return left * min(10, max(0.1, copyElapsed / done))
    }
}
