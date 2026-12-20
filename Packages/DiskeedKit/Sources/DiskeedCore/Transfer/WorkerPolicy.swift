import Foundation

/// Compares consecutive windows of similar files. Never use a large-file phase to tune a small-file queue.
struct WorkerPolicy {
    private(set) var workers: Int
    private let ceiling: Int
    private var previous: (workers: Int, throughput: Double, bucket: Int)?
    private(set) var settled = false

    init(network: Bool, rotational: Bool, sameDisk: Bool) {
        ceiling = rotational ? (sameDisk ? 1 : 2) : network ? 16 : 8
        workers = min(ceiling, network ? 12 : 8)
        settled = rotational
    }

    mutating func observe(seconds: Double, files: Int, bytes: Int64, failures: Int) {
        guard !settled, seconds > 0, files > 0 else { return }
        if failures > 0 { workers = max(1, workers / 2); settled = true; return }
        let bucket = SizeHistogram.bucket(bytes / Int64(files))
        // A file contributes one unit of setup work, plus one unit per 256 KiB transferred.
        let throughput = (Double(files) + Double(bytes) / Double(256 << 10)) / seconds
        if let previous {
            if previous.bucket != bucket {
                workers = previous.workers
            } else if throughput < previous.throughput * (workers > previous.workers ? 1.08 : 0.97) {
                workers = previous.workers
            }
            settled = true
        } else {
            previous = (workers, throughput, bucket)
            workers = ceiling > workers ? ceiling : max(1, workers / 2)
        }
    }
}

/// Spread concurrent SMB directory mutations across parents. Keep each parent's order and bound scratch space.
enum SMBQueue {
    static func interleave(_ files: inout [CopyItem], check: () throws -> Void) rethrows {
        let limit = 4096
        for start in stride(from: 0, to: files.count, by: limit) {
            try check()
            let end = min(start + limit, files.count)
            var parents = [Substring: Int]()
            var groups = [[CopyItem]]()
            for i in start..<end {
                let path = files[i].relative
                let parent = path[..<(path.lastIndex(of: "/") ?? path.startIndex)]
                let index = parents[parent, default: groups.count]
                if index == groups.count {
                    parents[parent] = index
                    groups.append([])
                }
                groups[index].append(files[i])
            }
            guard groups.count > 1 else { continue }
            var active = Array(groups.indices)
            var output = start, row = 0
            while !active.isEmpty {
                for index in active {
                    files[output] = groups[index][row]
                    output += 1
                }
                row += 1
                active.removeAll { groups[$0].count == row }
            }
        }
    }
}
