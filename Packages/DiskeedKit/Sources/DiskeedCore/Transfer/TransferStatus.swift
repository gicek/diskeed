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
            case .preparing: localized("Preparing")
            case .copying: localized("Copying")
            case .flushing: localized("Writing to the disk")
            case .verifying: localized("Verifying")
            case .finished: localized("Finished")
            case .cancelled: localized("Canceled")
            case .failed: localized("Failed")
            }
        }
    }
    /// What a copy waits for while no data moves, so that the page can say more than 0 %.
    public enum Wait: Equatable, Sendable {
        /// The engine asks the destination what it supports. A server may take its time to answer.
        case checkingDestination
        case creatingFolders(done: Int, total: Int)
        /// The current file is still in iCloud, and its data has to be downloaded first.
        case downloading(name: String)
        /// The files are written, and new folders get their dates and permissions.
        case finishingFolders(done: Int, total: Int)
        /// Neither data nor files have moved for this many seconds, for example while a disk wakes up.
        case stalled(seconds: Double)

        public var text: String {
            switch self {
            case .checkingDestination: localized("Checking the destination")
            case .creatingFolders(let done, let total): localized("Creating folders: \(done) of \(total)")
            case .downloading(let name): localized("Downloading “\(name)” from iCloud")
            case .finishingFolders(let done, let total): localized("Setting the dates and permissions of folders: \(done) of \(total)")
            case .stalled(let seconds): localized("Waiting for the disks: nothing written for \(Fmt.duration(seconds))")
            }
        }
    }

    /// Seconds without progress from which a copy counts as waiting.
    public static let stallSeconds = 5.0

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
    var verificationTotal: Int64?
    /// Bytes written, without skipped and cloned files.
    public var written: Int64 = 0
    /// Bytes of large files that an interrupted copy had written and that this one kept.
    public var resumed: Int64 = 0
    public var currentFile = ""
    public var currentSize: Int64 = 0
    /// The current file is still in iCloud.
    public var isDownloading = false
    /// Folders of the plan that exist at the destination. The total is zero until the engine has started.
    public var foldersDone = 0
    public var foldersTotal = 0
    /// New folders that got their dates and permissions after the files, of all new folders. Zero until then.
    public var foldersFinished = 0
    public var foldersToFinish = 0
    /// The active time at which data or files last moved.
    public var lastProgress = 0.0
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

    /// What the copy waits for. Nil while data moves, and while it is paused.
    public var wait: Wait? {
        guard !paused else { return nil }
        switch phase {
        case .preparing:
            return foldersTotal == 0 ? .checkingDestination : .creatingFolders(done: foldersDone, total: foldersTotal)
        case .copying:
            if foldersToFinish > 0 { return .finishingFolders(done: foldersFinished, total: foldersToFinish) }
            if isDownloading, !currentFile.isEmpty { return .downloading(name: (currentFile as NSString).lastPathComponent) }
            let idle = elapsed - lastProgress
            return idle >= Self.stallSeconds ? .stalled(seconds: idle) : nil
        default:
            return nil
        }
    }

    private var filesLeft: Int { max(0, filesTotal - filesDone) }
    private var bytesLeft: Int64 { max(0, bytesTotal - bytesDone) }

    private func secondsLeft(_ e: TransferEstimate) -> Double {
        let folders = foldersTotal > 0 ? Double(max(0, foldersTotal - foldersDone)) / Double(foldersTotal) : 0
        return e.seconds(bytes: bytesLeft, files: filesLeft) + (e.folderSeconds ?? 0) * folders
    }

    /// Progress by expected time. By data, it would stay near the end while a last batch of small files is copied.
    public func fraction(_ estimate: TransferEstimate?) -> Double {
        // Before the engine has set the totals, nothing would be left, which reads as almost done.
        if phase == .preparing, estimate == nil || foldersTotal == 0 { return 0 }
        if phase == .verifying {
            let total = verificationTotal ?? (written + resumed)
            return total > 0 ? min(1, Double(verifyBytes) / Double(total)) : 1
        }
        if isActive, let e = estimate, e.seconds > 0 {
            return min(phase == .flushing ? 1 : 0.99, max(0, 1 - secondsLeft(e) / e.seconds))
        }
        if bytesTotal > 0 { return Double(bytesDone) / Double(bytesTotal) }
        return filesTotal > 0 ? Double(filesDone) / Double(filesTotal) : 0
    }

    /// Remaining time: the expected time for the rest, corrected by how the copy has performed so far.
    public func remaining(_ estimate: TransferEstimate?) -> Double? {
        guard let e = estimate, phase == .preparing || phase == .copying, copyElapsed > 2, e.seconds > 0 else { return nil }
        // Large files come last, and only the bandwidth matters for them.
        if currentSize >= CopyEngine.pooledLimit, rate > 0 {
            // A protocol flush can make one half-second sample anomalously slow or fast.
            let recent = samples.suffix(7).reversed().prefix { $0.rate > 0 && $0.filesPerSecond < 3 }
            guard recent.count >= 3 else { return Double(bytesLeft) / rate }
            let rates = recent.map(\.rate).sorted()
            return Double(bytesLeft) / rates[rates.count / 2]
        }
        let left = secondsLeft(e), done = e.seconds - left
        guard done > 0.5 else { return nil }
        return left * min(10, max(0.1, copyElapsed / done))
    }
}
