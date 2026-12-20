import Foundation

public struct DiskRate: Sendable, Hashable {
    public var read = 0.0, write = 0.0
    public init(read: Double = 0, write: Double = 0) {
        self.read = read
        self.write = write
    }
    public var total: Double { read + write }
}

public struct ProcessRate: Identifiable, Sendable, Hashable {
    public let pid: Int32
    public let name: String
    public let path: String
    public let read: Double, write: Double
    /// The processes of an app change, so the path of the app is the stable identity.
    public let id: String
    /// The app that a process belongs to.
    public let appPath: String?

    /// Works out the app once. Sorting and grouping ask for the identity many times.
    init(pid: Int32, name: String, path: String, read: Double, write: Double) {
        self.pid = pid
        self.name = name
        self.path = path
        self.read = read
        self.write = write
        appPath = Processes.app(containing: path)
        id = appPath ?? (path.isEmpty ? "\(pid)" : path)
    }
    public var total: Double { read + write }
    /// Slower apps are not listed.
    static let notable = 50_000.0

    /// One entry per app, fastest first. Browsers and similar apps use several helper processes, which are added up.
    /// The process with the lowest number gives the entry its name, so that the name does not change between samples.
    static func grouped(_ processes: [ProcessRate], limit: Int) -> [ProcessRate] {
        var groups: [String: ProcessRate] = [:]
        for p in processes {
            guard let old = groups[p.id] else { groups[p.id] = p; continue }
            let first = old.pid < p.pid ? old : p
            groups[p.id] = ProcessRate(
                pid: first.pid, name: first.name, path: first.path, read: old.read + p.read, write: old.write + p.write)
        }
        return Array(groups.values.filter { $0.total >= notable }.sorted { ($0.total, $1.id) > ($1.total, $0.id) }.prefix(limit))
    }
}

/// Turns the difference between two samples into rates. Every user needs its own instance.
public final class ActivitySampler {
    struct Counters { let read: UInt64, write: UInt64 }
    private var lastDisks: [String: Counters] = [:]
    private var lastDiskTime = 0.0
    private var lastProcs: [Int32: (read: UInt64, write: UInt64)] = [:]
    private var lastProcTime = 0.0
    /// The BSD name of the disk behind each driver, by registry ID. A driver keeps its disk, and an ID is not used again.
    private var diskNames: [UInt64: String] = [:]
    public init() {}

    private func counters() -> [String: Counters] {
        var out: [String: Counters] = [:], names: [UInt64: String] = [:]
        for d in RegEntry.services("IOBlockStorageDriver") {
            guard let id = d.id, let s = d.dict("Statistics"),
                let bsd = diskNames[id] ?? d.children.first(where: { $0.isKind(of: "IOMedia") })?.string("BSD Name")
            else { continue }
            names[id] = bsd
            // A driver without counters has no rate. Zero would look like a disk that does nothing.
            guard let read = (s["Bytes (Read)"] as? NSNumber)?.uint64Value, let write = (s["Bytes (Write)"] as? NSNumber)?.uint64Value
            else { continue }
            out[bsd] = Counters(read: read, write: write)
        }
        // Forgets the drivers that are gone.
        diskNames = names
        return out
    }

    /// Rates by BSD name of the whole disk. Empty on the first call.
    public func disks() -> [String: DiskRate] {
        let cur = counters(), t = now(), dt = t - lastDiskTime
        defer { lastDisks = cur; lastDiskTime = t }
        guard lastDiskTime > 0, dt > 0.01 else { return [:] }
        var out: [String: DiskRate] = [:]
        for (k, c) in cur {
            guard let p = lastDisks[k], c.read >= p.read, c.write >= p.write else { continue }
            out[k] = DiskRate(read: Double(c.read - p.read) / dt, write: Double(c.write - p.write) / dt)
        }
        return out
    }

    /// Only sees the processes of the current user.
    public func processes(limit: Int = 8) -> [ProcessRate] {
        let t = now(), dt = t - lastProcTime
        var current: [Int32: (read: UInt64, write: UInt64)] = [:]
        var active: [ProcessRate] = []
        for pid in Processes.own() {
            var info = rusage_info_v4()
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard status == 0 else { continue }
            let c = (read: info.ri_diskio_bytesread, write: info.ri_diskio_byteswritten)
            current[pid] = c
            guard lastProcTime > 0, dt > 0.01, let p = lastProcs[pid], c.read >= p.read, c.write >= p.write else { continue }
            let read = Double(c.read - p.read) / dt, write = Double(c.write - p.write) / dt
            // The helpers of an app can each be slow and still add up, so only idle processes are left out here.
            guard read + write > 0 else { continue }
            let path = Processes.path(pid)
            let name = path.isEmpty ? Processes.name(pid) : (path as NSString).lastPathComponent
            active.append(ProcessRate(pid: pid, name: name, path: path, read: read, write: write))
        }
        lastProcs = current
        lastProcTime = t
        return ProcessRate.grouped(active, limit: limit)
    }
}
