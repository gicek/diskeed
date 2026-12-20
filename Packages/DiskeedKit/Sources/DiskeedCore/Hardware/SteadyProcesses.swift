import Foundation

/// Steadies a process list: rates are smoothed, a process stays for a few seconds after it stops, and the order changes only
/// at intervals.
public struct SteadyProcesses: Sendable {
    private struct Entry {
        var process: ProcessRate
        var read: Double
        var write: Double
        var active: Double
        var total: Double { read + write }
    }

    private var entries: [Entry] = []
    private var sorted = -Double.infinity
    private let limit: Int
    private let hold: Double
    private let resort: Double

    public init(limit: Int = 6, hold: Double = 6, resort: Double = 5) {
        self.limit = limit
        self.hold = hold
        self.resort = resort
    }

    public mutating func update(_ list: [ProcessRate], at time: Double) -> [ProcessRate] {
        var fresh = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for i in entries.indices {
            let p = fresh.removeValue(forKey: entries[i].process.id)
            entries[i].read += ((p?.read ?? 0) - entries[i].read) * 0.4
            entries[i].write += ((p?.write ?? 0) - entries[i].write) * 0.4
            if let p {
                entries[i].active = time
                entries[i].process = p
            }
        }
        entries.removeAll { time - $0.active > hold }
        for p in fresh.values.sorted(by: { $0.total > $1.total }) {
            let entry = Entry(process: p, read: p.read, write: p.write, active: time)
            if entries.count < limit {
                entries.append(entry)
                continue
            }
            // In a full list, only a clearly more active process replaces the least active one. The others keep their place.
            guard let weakest = entries.indices.min(by: { entries[$0].total < entries[$1].total }),
                p.total > max(ProcessRate.notable, entries[weakest].total * 2)
            else { break }
            entries[weakest] = entry
        }
        if time - sorted >= resort {
            entries.sort { $0.total > $1.total }
            sorted = time
        }
        return entries.map {
            ProcessRate(pid: $0.process.pid, name: $0.process.name, path: $0.process.path, read: $0.read, write: $0.write)
        }
    }
}
