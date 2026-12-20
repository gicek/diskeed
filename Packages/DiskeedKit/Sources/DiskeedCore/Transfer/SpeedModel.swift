import Foundation

/// How fast a volume is. Speeds are in bytes per second, overheads in seconds per file.
public struct SpeedProfile: Codable, Hashable, Sendable {
    public var read: Double
    public var write: Double
    public var createOverhead: Double
    public var openOverhead: Double
    public var measured: Bool
    /// Write speed for files of a few megabytes. Without a measurement, 70% of the sequential speed.
    public var mediumWrite: Double?
    /// Observed sustained write transition on the same disk and link.
    var cacheBytes: Double?
    var sustainedWrite: Double?
    public var pooledWrite: Double { mediumWrite ?? write * 0.7 }

    public init(read: Double, write: Double, createOverhead: Double, openOverhead: Double, measured: Bool, mediumWrite: Double? = nil) {
        self.mediumWrite = mediumWrite
        self.read = read; self.write = write
        self.createOverhead = createOverhead; self.openOverhead = openOverhead; self.measured = measured
    }

    /// The typical time to create a file on an external disk with APFS.
    static let externalAPFSCreate = 0.3e-3

    /// Typical values for a volume that was not benchmarked.
    public static func estimated(for v: VolumeInfo) -> SpeedProfile {
        let bw: (Double, Double) =
            switch v.kind {
            case .internalDisk where v.link == nil: (5e9, 4e9)
            case .network: (110e6, 110e6)
            default: v.link.map { ($0.practical, $0.practical * 0.9) } ?? (v.protocolName == "SD" ? (90e6, 60e6) : (400e6, 350e6))
            }
        let create: Double =
            switch (v.kind, v.fileSystem) {
            case (.network, _): 8e-3
            case (_, FileSystem.apfs) where v.kind == .internalDisk: 0.06e-3
            case (_, FileSystem.apfs), (_, FileSystem.hfs): externalAPFSCreate
            default: 2.0e-3  // External SSDs with exFAT take several milliseconds per file.
            }
        return SpeedProfile(read: bw.0, write: bw.1, createOverhead: create, openOverhead: create / 3, measured: false)
    }
}

/// The number and total size of files by size range.
public struct SizeHistogram: Codable, Sendable, Hashable {
    public static let labels = ["< 16 KB", "16 KB – 1 MB", "1 – 16 MB", "16 – 256 MB", "> 256 MB"]
    public static let limits: [Int64] = [16 << 10, 1 << 20, 16 << 20, 256 << 20, .max]
    /// Files from this range on count with the sequential speed, smaller ones with the speed of files of a few megabytes.
    static let firstSequential = 3
    /// The first range of large files. `Diagnosis.smallFile` is where it begins.
    static let firstLarge = 2
    public var counts = [Int](repeating: 0, count: 5)
    public var bytes = [Int64](repeating: 0, count: 5)
    public init() {}
    public static func bucket(_ size: Int64) -> Int { limits.firstIndex { size < $0 } ?? 4 }
    public mutating func add(_ size: Int64) { let b = Self.bucket(size); counts[b] += 1; bytes[b] += size }
    public mutating func remove(_ size: Int64) { let b = Self.bucket(size); counts[b] -= 1; bytes[b] -= size }
    public mutating func merge(_ o: SizeHistogram) { for i in 0..<5 { counts[i] += o.counts[i]; bytes[i] += o.bytes[i] } }
    public var totalCount: Int { counts.reduce(0, +) }
    public var totalBytes: Int64 { bytes.reduce(0, +) }
    public var averageSize: Int64 { totalCount > 0 ? totalBytes / Int64(totalCount) : 0 }
}

public struct TransferEstimate: Codable, Sendable, Hashable {
    /// The bandwidth of a purely sequential copy.
    public let bandwidth: Double
    /// The bandwidth of files below 64 MB. Older records do not have it.
    public var pooled: Double?
    public let perFile: Double
    /// Expected seconds for each size range.
    public let bucketSeconds: [Double]
    public let totalBytes: Int64
    /// The data that counts with `bandwidth`. Older records do not have it.
    public var sequentialBytes: Int64?
    /// Whether the side that sets the speed was benchmarked.
    public let measured: Bool
    /// Present only for estimates calibrated with recent transfers.
    var calibrated: Bool?
    /// Expected seconds to create the folders, which comes before the files. Older records do not have it.
    public var folderSeconds: Double?
    public var seconds: Double { bucketSeconds.reduce(0, +) + (folderSeconds ?? 0) }

    /// Expected time for the files that are left of a copy. Large files come last, so what is left is theirs first. With
    /// everything left, the result is `seconds` without the folders.
    func seconds(bytes: Int64, files: Int) -> Double {
        let sequential = min(bytes, sequentialBytes ?? 0)
        return Double(bytes - sequential) / (pooled ?? bandwidth) + Double(sequential) / bandwidth + Double(files) * perFile
    }

    /// A reasonable average speed for this mix of files.
    public var expectedRate: Double { seconds > 0 ? Double(totalBytes) / seconds : 0 }
    /// The share of time spent on files below 1 MB.
    public var smallFileShare: Double { seconds > 0 ? bucketSeconds[..<SizeHistogram.firstLarge].reduce(0, +) / seconds : 0 }

    /// The expected speed for files of a given size.
    public func rate(forFileSize s: Int64) -> Double {
        let sequential = SizeHistogram.bucket(s) >= SizeHistogram.firstSequential
        return s > 0 ? Double(s) / (Double(s) / (sequential ? bandwidth : pooled ?? bandwidth) + perFile) : 0
    }
}

public enum SpeedModel {
    public static func estimate(
        _ h: SizeHistogram, folders: Int = 0, from src: SpeedProfile, to dst: SpeedProfile,
        sameDisk: Bool, recentPerFile: Double? = nil
    ) -> TransferEstimate {
        func limit(_ w: Double) -> Double { sameDisk ? 1 / (1 / src.read + 1 / w) : min(src.read, w) }
        let sequential = Double(h.bytes[SizeHistogram.firstSequential...].reduce(0, +))
        var bw = limit(dst.write)
        if let boundary = dst.cacheBytes, let steady = dst.sustainedWrite, boundary > 0, boundary < sequential,
            steady > 0, steady < dst.write
        {
            let seconds = boundary / bw + (sequential - boundary) / limit(steady)
            bw = sequential / seconds
        }
        let pooled = limit(dst.pooledWrite)
        let recent = recentPerFile.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let per = recent ?? (src.openOverhead + dst.createOverhead)
        let first = SizeHistogram.firstSequential
        let secs = (0..<5).map { Double(h.bytes[$0]) / ($0 < first ? pooled : bw) + Double(h.counts[$0]) * per }
        return TransferEstimate(
            bandwidth: bw, pooled: pooled, perFile: per, bucketSeconds: secs, totalBytes: h.totalBytes,
            sequentialBytes: h.bytes[first...].reduce(0, +),
            // If the source is clearly faster, only the benchmark of the destination matters.
            measured: recent == nil && dst.measured && (src.measured || src.read > dst.write * 1.5),
            calibrated: recent == nil ? nil : true,
            folderSeconds: Double(folders) * dst.createOverhead)
    }
}
