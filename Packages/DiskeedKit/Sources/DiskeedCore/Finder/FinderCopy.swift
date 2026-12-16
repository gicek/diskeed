import Foundation

/// One copy made in Finder. Several selected items count as one copy.
public struct FinderCopy: Identifiable, Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable {
        case copying, finished, stopped

        public var title: String {
            switch self {
            case .copying: localized("Copying")
            case .finished: localized("Finished")
            case .stopped: localized("Not finished")
            }
        }
    }
    public var id = UUID()
    public var destination: String
    public var names: [String] = []
    public var state = State.copying
    public var started = Date()
    public var elapsed = 0.0
    /// File data only, without the fixed amount that Finder adds per item.
    public var bytesTotal: Int64 = 0, bytesDone: Int64 = 0
    public var itemsTotal = 0, itemsDone = 0
    /// What was done before watching began. Left out of the average speed.
    public var bytesBefore: Int64 = 0
    public var rate = 0.0, itemsPerSecond = 0.0
    public var currentFile = ""
    public var samples: [TransferSample] = []
    public var histogram = SizeHistogram()
    /// The source file that Finder has open. Usually not visible.
    public var sourceFile: String?
    /// Bytes read per physical disk during the copy, used to infer the source disk.
    public var diskReads: [String: Double] = [:]

    public init(destination: String) { self.destination = destination }

    public var isActive: Bool { state == .copying }
    public var isPreparing: Bool { isActive && itemsTotal == 0 }
    public var title: String {
        guard let f = names.first else { return (destination as NSString).lastPathComponent }
        switch names.count {
        case 1: return f
        case 2: return localized("“\(f)” and “\(names[1])”")
        default: return localized("“\(f)” and \(names.count - 1) more items")
        }
    }
    public var fraction: Double {
        bytesTotal > 0
            ? min(1, Double(bytesDone) / Double(bytesTotal)) : itemsTotal > 0 ? min(1, Double(itemsDone) / Double(itemsTotal)) : 0
    }
    /// The copied items at their source, for comparing them with the copies. Known only if Finder showed a source file
    /// that lies in one of the items: the folder of that item is the folder of all of them.
    public var originals: [String]? {
        guard let sourceFile, !names.isEmpty else { return nil }
        var path = sourceFile as NSString
        while path.length > 1 {
            if names.contains(path.lastPathComponent) {
                let folder = path.deletingLastPathComponent as NSString
                return names.map { folder.appendingPathComponent($0) }
            }
            path = path.deletingLastPathComponent as NSString
        }
        return nil
    }

    public var averageRate: Double { elapsed > 0.5 ? Double(bytesDone - bytesBefore) / elapsed : 0 }
    public var averageSize: Int64 { itemsTotal > 0 ? bytesTotal / Int64(itemsTotal) : 0 }
    public var peakRate: Double { samples.map(\.rate).max() ?? 0 }

    /// Splits the elapsed time into small and large files, by the average file size of each sample.
    public var phases: (smallSeconds: Double, smallItems: Double, smallBytes: Double, largeSeconds: Double, largeBytes: Double) {
        var r = (0.0, 0.0, 0.0, 0.0, 0.0), last = 0.0, small = averageSize < Diagnosis.smallFile
        for s in samples {
            let dt = max(0, s.time - last); last = s.time
            // A gap without progress belongs to the phase before it.
            if s.rate > 0 || s.filesPerSecond > 0 {
                small = Diagnosis.isSmallFilePhase(rate: s.rate, filesPerSecond: s.filesPerSecond)
            }
            if small { r.0 += dt; r.1 += s.filesPerSecond * dt; r.2 += s.rate * dt } else { r.3 += dt; r.4 += s.rate * dt }
        }
        return r
    }

    /// Remaining time from the bandwidth and the cost per file, preferably as observed during this copy.
    public func remaining(_ e: TransferEstimate?) -> Double? {
        guard isActive, itemsTotal > 0, elapsed > 2 else { return nil }
        func mean(_ v: ArraySlice<Double>) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
        let steady = samples.filter { $0.filesPerSecond < 3 && $0.rate > 0 }.map(\.rate).suffix(16)
        guard let bw = mean(steady) ?? e?.bandwidth, bw > 0 else { return nil }
        let per = samples.filter { $0.filesPerSecond >= 3 }.map { max(0, 1 / $0.filesPerSecond - $0.rate / $0.filesPerSecond / bw) }.suffix(
            16)
        return Double(max(0, bytesTotal - bytesDone)) / bw + Double(max(0, itemsTotal - itemsDone)) * (mean(per) ?? e?.perFile ?? 0)
    }

    /// Progress by time. Small files hold little data but take long, so progress by data would stay near zero.
    public func timeFraction(_ e: TransferEstimate?) -> Double {
        guard isActive else { return state == .finished ? 1 : fraction }
        guard let left = remaining(e), elapsed + left > 0 else { return fraction }
        // The elapsed time is unknown when the copy was joined midway, so use the data.
        return bytesBefore > 0 ? fraction : min(0.99, elapsed / (elapsed + left))
    }

    /// Infers the source volume from the open file, or else from the disk that read about as much as was copied.
    public func sourceVolume(_ volumes: [VolumeInfo]) -> VolumeInfo? {
        if let s = sourceFile { return VolumeInspector.volume(for: s, in: volumes) }
        let copied = Double(bytesDone - bytesBefore), target = VolumeInspector.volume(for: destination, in: volumes)
        guard copied > 5e6 else { return nil }
        let physical = volumes.filter { $0.kind != .diskImage && $0.wholeDisk != nil }
        let best = physical.filter { $0.wholeDisk != target?.wholeDisk }.max {
            (diskReads[$0.wholeDisk!] ?? 0) < (diskReads[$1.wholeDisk!] ?? 0)
        }
        if let b = best, (diskReads[b.wholeDisk!] ?? 0) > copied * 0.5 { return b }
        if let t = target, let d = t.wholeDisk, (diskReads[d] ?? 0) > copied * 0.5 { return t }
        return nil
    }
}

/// The file sizes of one copied item, taken from file system events.
final class CopiedFiles {
    private static let cap = 300_000
    private var sizes: [String: Int64] = [:]
    private(set) var directories = Set<String>()
    private(set) var last = ""
    private(set) var histogram = SizeHistogram()
    var count: Int { sizes.count }
    /// Without the last file, which may still be growing.
    var settled: SizeHistogram {
        var h = histogram
        if let s = sizes[last] { h.remove(s) }
        return h
    }

    struct Snapshot { let all: SizeHistogram, settled: SizeHistogram, count: Int, folders: Int, last: String }
    var snapshot: Snapshot { Snapshot(all: histogram, settled: settled, count: count, folders: directories.count, last: last) }

    /// Adds an item with its current size on the disk.
    func add(_ path: String, isDirectory: Bool) {
        var st = stat()
        if isDirectory {
            add(path, isDirectory: true, size: 0)
        } else if lstat(path, &st) == 0 {
            add(path, isDirectory: false, size: Int64(st.st_size))
        }
    }

    func add(_ path: String, isDirectory: Bool, size: Int64) {
        if isDirectory { if directories.count < Self.cap { directories.insert(path) }; return }
        last = path
        if let old = sizes[path] { if old == size { return }; histogram.remove(old) } else if sizes.count >= Self.cap { return }
        sizes[path] = size; histogram.add(size)
    }
}
