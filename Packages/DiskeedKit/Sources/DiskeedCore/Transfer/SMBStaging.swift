import Foundation

/// Keep temporary creates off a busy SMB directory. Only a new, private, flat folder is eligible.
struct SMBStaging: Sendable {
    let path: String
    private let device: dev_t
    private let inode: ino_t

    static func privateDirectory(_ path: String) -> stat? {
        var s = stat()
        guard lstat(path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR, s.st_mode & 0o777 == 0o700,
            s.st_uid == geteuid(), s.st_ino != 0
        else { return nil }
        if let acl = acl_get_file(path, ACL_TYPE_EXTENDED) {
            acl_free(UnsafeMutableRawPointer(acl))
            return nil
        }
        return errno == ENOENT ? s : nil
    }

    static func prepare(in parent: String) -> [Self] {
        guard let root = privateDirectory(parent) else { return [] }
        var result = [Self]()
        for _ in 0..<4 {
            let path = parent + "/Diskeed-" + UUID().uuidString
            guard mkdir(path, 0o700) == 0 else { break }
            guard let s = privateDirectory(path), s.st_dev == root.st_dev else {
                rmdir(path)
                break
            }
            result.append(Self(path: path, device: s.st_dev, inode: s.st_ino))
        }
        if result.count == 4 { return result }
        result.forEach { $0.removeIfEmpty() }
        return []
    }

    var isOriginal: Bool {
        var s = stat()
        return lstat(path, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR && s.st_dev == device && s.st_ino == inode
    }

    func removeIfEmpty() {
        if isOriginal { rmdir(path) }
    }
}

/// Compare publish latency and completion rate in bounded windows. Slow servers need fewer outstanding directory operations.
struct SMBDepth {
    private(set) var workers = 12
    private var last: (rate: Double, latency: Double)?
    private var ceiling = 16

    mutating func observe(seconds: Double, count: Int, latency: Double, failures: Int) {
        if failures > 0 {
            workers = max(2, workers / 2)
            ceiling = workers
            last = nil
            return
        }
        guard count >= 24, seconds > 0, latency > 0 else { return }
        let rate = Double(count) / seconds
        defer { last = (rate, latency) }
        if let last {
            if latency > last.latency * 1.25 && rate < last.rate * 1.08 {
                workers = min(ceiling, max(6, workers - 2))
            } else if latency < last.latency * 0.85 || rate > last.rate * 1.1 {
                workers = min(ceiling, workers + 2)
            }
        } else if latency > 0.6 {
            workers = min(ceiling, 10)
        } else if latency < 0.15 {
            workers = min(ceiling, 16)
        }
    }
}
