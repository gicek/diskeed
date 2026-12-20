import Foundation

public struct BenchmarkResult: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var date = Date()
    public var volumeKey = ""
    public var volumeName = ""
    public var linkName = ""
    /// The port the disk was connected to, such as "Port-USB-C@3". Older results do not have it.
    public var portKey: String?
    public var testBytes: Int64 = 0
    public var seqRead = 0.0, seqWrite = 0.0
    /// Random 4 KiB access, in operations per second. Q means 16 parallel requests.
    public var randRead1 = 0.0, randWrite1 = 0.0
    public var randReadQ = 0.0, randWriteQ = 0.0
    /// Small files, in seconds per file.
    public var createOverhead = 0.0, openOverhead = 0.0
    public var smallFilesPerSecond = 0.0
    /// Speed of writing many 8 MB files. Older results do not have it.
    public var mediumWrite: Double?
    /// The speed of a sustained write, every 0.5 seconds. Empty if it was not tested.
    public var sustained: [Double] = []
    public init() {}

    public var profile: SpeedProfile {
        var profile = SpeedProfile(
            read: seqRead, write: seqWrite, createOverhead: createOverhead, openOverhead: openOverhead, measured: true,
            mediumWrite: mediumWrite)
        if let cliff = cacheCliff {
            profile.cacheBytes = cliff.bytes
            profile.sustainedWrite = cliff.after
        }
        return profile
    }

    /// Seconds between the values of `sustained`.
    public static let sustainedInterval = 0.5

    public var cacheCliff: CacheCliff? { CacheCliff(sustained) }
}

/// The point of a long write after which the average speed is below 60% of the speed before it. The write cache is full there.
public struct CacheCliff: Sendable {
    /// Data written up to this point.
    public let bytes: Double
    public let before: Double
    public let after: Double

    /// Speeds at a fixed interval.
    public init?(_ rates: [Double], interval: Double = BenchmarkResult.sustainedInterval) {
        self.init(rates.map { (rate: $0, seconds: interval) })
    }

    /// Speeds that each lasted for a number of seconds.
    init?(_ samples: [(rate: Double, seconds: Double)]) {
        guard samples.count >= 12 else { return nil }
        let bytes = samples.reduce(0) { $0 + $1.rate * $1.seconds }, seconds = samples.reduce(0) { $0 + $1.seconds }
        var best: CacheCliff?, bytesBefore = 0.0, secondsBefore = 0.0
        // At least four samples before and six after the point make the averages meaningful.
        for (i, sample) in samples.dropLast(6).enumerated() {
            bytesBefore += sample.rate * sample.seconds
            secondsBefore += sample.seconds
            guard i >= 3, secondsBefore > 0, seconds > secondsBefore else { continue }
            let before = bytesBefore / secondsBefore, after = (bytes - bytesBefore) / (seconds - secondsBefore)
            guard before > 0, after / before < 0.6 else { continue }
            if let b = best, after / before >= b.after / b.before { continue }
            best = CacheCliff(bytes: bytesBefore, before: before, after: after)
        }
        guard let best else { return nil }
        self = best
    }

    private init(bytes: Double, before: Double, after: Double) {
        self.bytes = bytes
        self.before = before
        self.after = after
    }
}

public enum BenchmarkStage: CaseIterable, Sendable {
    case seqWrite, seqRead, randWrite, randRead, smallFiles, sustained

    public var title: String {
        switch self {
        case .seqWrite: localized("Sequential write")
        case .seqRead: localized("Sequential read")
        case .randWrite: localized("Random write 4K")
        case .randRead: localized("Random read 4K")
        case .smallFiles: localized("Small files")
        case .sustained: localized("Sustained write")
        }
    }
}

public struct BenchmarkProgress: Sendable {
    public var stage: BenchmarkStage
    public var fraction: Double
    public var rate: Double
    public var partial: BenchmarkResult
}

public enum BenchmarkError: LocalizedError {
    case cancelled, readOnly, noSpace(Int64)
    public var errorDescription: String? {
        switch self {
        case .cancelled: localized("The benchmark was canceled.")
        case .readOnly: localized("This volume is read only and cannot be tested.")
        case .noSpace(let n): localized("Not enough free space. At least \(Fmt.bytes(n)) are required.")
        }
    }
}

/// Measures a volume. `run` blocks, so call it on a background thread.
public final class Benchmark: Sendable {
    /// The same number as in the copy engine, so that the measured cost per file applies to copies.
    static let smallWorkers = CopyEngine.smallWorkers
    static let folderPrefix = ".diskeed-bench-"

    private let cancelled = Locked(false)
    private let result = Locked(BenchmarkResult())
    private let report: @Sendable (BenchmarkProgress) -> Void
    private let volume: VolumeInfo
    private let size: Int64
    private let sustainedBytes: Int64

    public init(
        volume: VolumeInfo, size: Int64 = 1 << 30, sustainedBytes: Int64 = 0,
        report: @escaping @Sendable (BenchmarkProgress) -> Void
    ) {
        self.volume = volume; self.size = size; self.sustainedBytes = sustainedBytes; self.report = report
    }

    public func cancel() { cancelled.withLock { $0 = true } }
    private func check() throws { if cancelled.current { throw BenchmarkError.cancelled } }

    static func baseDirectory(for v: VolumeInfo) -> String {
        v.isStartup ? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].path : v.path
    }

    /// A folder that nothing wrote to for this long belongs to a benchmark that ended without cleaning up.
    static let staleAge = 3600.0

    static func marker(in folder: String, create: Bool) -> Int32? {
        let path = folder + "/.diskeed-owner"
        let fd = open(path, O_RDWR | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK | O_EXLOCK | (create ? O_CREAT | O_EXCL : 0), 0o600)
        guard fd >= 0 else { return nil }
        guard matchesSingleFile(fd, path) else { close(fd); return nil }
        return fd
    }

    /// Removes folders left by a crash. Only names in the format of this app match, and none that another benchmark,
    /// such as one of `diskeed-cli`, may still write to.
    static func removeStale(in base: String, now: Date = Date()) {
        let fm = FileManager.default
        for n in (try? fm.contentsOfDirectory(atPath: base)) ?? [] where n.hasPrefix(folderPrefix) {
            guard UUID(uuidString: String(n.dropFirst(folderPrefix.count))) != nil else { continue }
            let folder = base + "/" + n
            guard let lock = marker(in: folder, create: false) else { continue }
            defer { close(lock) }
            guard let names = try? fm.contentsOfDirectory(atPath: folder),
                Set(names).isSubset(of: [".diskeed-owner", "test.bin", "sustained.bin", "medium", "small", "cold"])
            else { continue }
            let items = [folder] + names.map { folder + "/" + $0 }
            guard
                items.allSatisfy({ path in
                    guard let date = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { return false }
                    return now.timeIntervalSince(date) >= staleAge
                }), matchesSingleFile(lock, folder + "/.diskeed-owner")
            else { continue }
            try? fm.removeItem(atPath: folder)
        }
    }

    public func run() throws -> BenchmarkResult {
        guard !volume.readOnly else { throw BenchmarkError.readOnly }
        let need = max(size + (64 << 20), sustainedBytes) + (2 << 30)
        guard volume.available > need else { throw BenchmarkError.noSpace(need) }
        let base = Self.baseDirectory(for: volume)
        Self.removeStale(in: base)
        let dir = base + "/" + Self.folderPrefix + UUID().uuidString
        try makeFolder(dir)
        let lock = Self.marker(in: dir, create: true)
        defer {
            try? FileManager.default.removeItem(atPath: dir)
            if let lock { close(lock) }
        }

        result.withLock {
            $0.volumeKey = volume.profileKey; $0.volumeName = volume.name; $0.portKey = volume.portKey
            $0.linkName = volume.link?.name ?? volume.protocolName; $0.testBytes = size
        }
        let file = dir + "/test.bin"
        let w = try writeStream(file, size, .seqWrite); result.withLock { $0.seqWrite = w }
        let r = try readStream(file); result.withLock { $0.seqRead = r }
        let w1 = try random(file, write: true, threads: 1), wq = try random(file, write: true, threads: 16)
        result.withLock {
            $0.randWrite1 = w1; $0.randWriteQ = wq
        }
        let r1 = try random(file, write: false, threads: 1), rq = try random(file, write: false, threads: 16)
        result.withLock {
            $0.randRead1 = r1; $0.randReadQ = rq
        }
        unlink(file)
        // Both belong to the stage of small files, which shows the rate of the first.
        let rate = try smallFiles(dir)
        try mediumFiles(dir, shownRate: rate)
        if sustainedBytes > 0 { _ = try writeStream(dir + "/sustained.bin", sustainedBytes, .sustained) }
        return result.current
    }

    private func emit(_ s: BenchmarkStage, _ f: Double, _ rate: Double) {
        report(BenchmarkProgress(stage: s, fraction: min(1, f), rate: rate, partial: result.current))
    }

    private func openDirect(_ path: String, _ flags: Int32) throws -> Int32 {
        let fd = open(path, flags | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXFailure("The test file could not be opened") }
        _ = fcntl(fd, F_NOCACHE, 1); _ = fcntl(fd, F_RDAHEAD, 0)
        return fd
    }

    private func writeStream(_ path: String, _ total: Int64, _ stage: BenchmarkStage) throws -> Double {
        let chunk = 8 << 20
        // Cycles through 64 MiB of random data, which the controller cannot compress or deduplicate.
        let buf = AlignedBuffer(chunk * 8, random: true)
        let fd = try openDirect(path, O_CREAT | O_WRONLY | O_TRUNC)
        defer { close(fd) }
        let start = now()
        var done: Int64 = 0, mark = start, markBytes: Int64 = 0, i = 0
        while done < total {
            try check()
            try writeFully(fd, buf.ptr + (i % 8) * chunk, chunk)
            done += Int64(chunk); i += 1
            let t = now()
            if stage == .sustained {
                // One value per interval, as `CacheCliff` expects. A slow block that spans several intervals counts for each.
                let intervals = Int((t - mark) / BenchmarkResult.sustainedInterval)
                guard intervals > 0 else { continue }
                let rate = Double(done - markBytes) / (t - mark)
                result.withLock { $0.sustained.append(contentsOf: [Double](repeating: rate, count: intervals)) }
                emit(stage, Double(done) / Double(total), rate)
                mark += Double(intervals) * BenchmarkResult.sustainedInterval
                markBytes += Int64(rate * Double(intervals) * BenchmarkResult.sustainedInterval)
            } else if t - mark >= 0.1 {
                emit(stage, Double(done) / Double(total), Double(done - markBytes) / (t - mark))
                mark = t; markBytes = done
            }
        }
        if fcntl(fd, F_FULLFSYNC) != 0 { fsync(fd) }
        let rate = Double(done) / (now() - start)
        emit(stage, 1, rate)
        return rate
    }

    private func readStream(_ path: String) throws -> Double {
        let chunk: Int64 = 4 << 20
        let next = Locked<Int64>(0), done = Locked<Int64>(0), failure = Locked<Error?>(nil)
        let fd = try openDirect(path, O_RDONLY)
        defer { close(fd) }
        let start = now(), finished = Locked(false)
        let ticker = DispatchSource.makeTimerSource(queue: .global())
        ticker.schedule(deadline: .now() + 0.1, repeating: 0.1)
        ticker.setEventHandler { [self] in
            let d = done.current
            // Under the lock, so that no progress follows the final result.
            finished.withLock { if !$0 { emit(.seqRead, Double(d) / Double(size), Double(d) / (now() - start)) } }
        }
        ticker.resume()
        runThreads(4) { [self] _ in
            let buf = AlignedBuffer(Int(chunk))
            while !cancelled.current, failure.current == nil {
                let off = next.withLock { v in
                    defer { v += chunk }; return v
                }
                if off >= size { return }
                let n = pread(fd, buf.ptr, Int(chunk), off)
                if n <= 0 { failure.withLock { $0 = POSIXFailure("The test file could not be read", code: n == 0 ? EIO : errno) }; return }
                done.withLock { $0 += Int64(n) }
            }
        }
        let rate = Double(done.current) / (now() - start)
        finished.withLock { $0 = true }; ticker.cancel()
        try check()
        if let e = failure.current { throw e }
        emit(.seqRead, 1, rate)
        return rate
    }

    /// Returns operations per second.
    private func random(_ path: String, write: Bool, threads: Int) throws -> Double {
        let seconds = 2.0, blocks = UInt64(max(1, size / 4096))
        let fd = try openDirect(path, write ? O_WRONLY : O_RDONLY)
        defer { close(fd) }
        let ops = Locked(0), failure = Locked<Error?>(nil)
        let stage: BenchmarkStage = write ? .randWrite : .randRead
        emit(stage, threads == 1 ? 0 : 0.5, 0)
        let start = now(), end = start + seconds
        runThreads(threads) { [self] _ in
            let buf = AlignedBuffer(16384, random: true)
            var n = 0
            while now() < end, !cancelled.current {
                let off = off_t(UInt64.random(in: 0..<blocks) * 4096)
                let r = write ? pwrite(fd, buf.ptr, 4096, off) : pread(fd, buf.ptr, 4096, off)
                if r != 4096 {
                    let code = r < 0 ? errno : EIO
                    failure.withLock { $0 = POSIXFailure("Random access failed", code: code) }
                    break
                }
                n += 1
            }
            ops.withLock { $0 += n }
        }
        if write { if fcntl(fd, F_FULLFSYNC) != 0 { fsync(fd) } }
        try check()
        if let e = failure.current { throw e }
        let iops = Double(ops.current) / (now() - start)
        emit(stage, threads == 1 ? 0.5 : 1, iops * 4096)
        return iops
    }

    /// Runs `body` for every index on as many threads as the copy engine uses, and returns the elapsed time.
    private func timed(_ count: Int, size: Int, _ body: @escaping @Sendable (Int, AlignedBuffer) throws -> Void) throws -> Double {
        let start = now()
        try runParallel(count, threads: Self.smallWorkers, context: { AlignedBuffer(size, random: true) }) { [self] i, buffer in
            try check()
            try body(i, buffer)
        }
        return now() - start
    }

    private func makeFolder(_ path: String) throws {
        guard mkdir(path, 0o700) == 0 else { throw POSIXFailure("The test folder could not be created on this volume") }
    }

    /// Files of a few megabytes, such as photos. The sequential result of one large file overrates them.
    private func mediumFiles(_ dir: String, shownRate: Double) throws {
        let count = 120, size = 8 << 20, folder = dir + "/medium"
        try makeFolder(folder)
        let written = Locked(0)
        // Leaves out the final synchronization. Its cost is nearly fixed and would distort such a small amount of data.
        let seconds = try timed(count, size: size) { [self] i, buffer in
            let fd = try openDirect("\(folder)/\(i)", O_CREAT | O_WRONLY | O_EXCL)
            defer { close(fd) }
            try writeFully(fd, buffer.ptr, size)
            let n = written.withLock { v in
                v += 1
                return v
            }
            emit(.smallFiles, Self.smallFilesShare + (1 - Self.smallFilesShare) * Double(n) / Double(count) * 0.99, shownRate)
        }
        let rate = Double(count * size) / seconds
        result.withLock { $0.mediumWrite = min(rate, $0.seqWrite) }
        emit(.smallFiles, 1, shownRate)
    }

    /// The part of the stage that the small files take. The medium files follow.
    private static let smallFilesShare = 0.6

    /// Returns the bytes per second of writing.
    private func smallFiles(_ dir: String) throws -> Double {
        // A server can take 100 ms per file, so fewer files keep the benchmark short.
        let network = volume.kind == .network
        let count = network ? 240 : 1200, size = 16 << 10, written = dir + "/small", cold = dir + "/cold"
        try makeFolder(written)
        emit(.smallFiles, 0, 0)
        // The steps of the copy engine: write a temporary file, set the times, and rename it without replacing.
        // On a server, the times come after closing.
        let exclusive = volumeSupports(VOL_CAP_INT_RENAME_EXCL, dir) ?? true
        var create = try timed(count, size: size) { i, buffer in
            let temporary = written + "/" + CopyEngine.temporaryName(network: network)
            let fd = open(temporary, O_CREAT | O_WRONLY | O_EXCL | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw POSIXFailure("The test file could not be created") }
            var isOpen = true
            defer { if isOpen { close(fd) } }
            if network { _ = fcntl(fd, F_NOCACHE, 1) }
            try writeFully(fd, buffer.ptr, size)
            var times = [timespec](repeating: timespec(tv_sec: 1_700_000_000, tv_nsec: 0), count: 2)
            if network {
                isOpen = false
                close(fd)
                utimensat(AT_FDCWD, temporary, &times, AT_SYMLINK_NOFOLLOW)
            } else {
                futimens(fd, &times)
            }
            let final = "\(written)/\(i)"
            guard (exclusive ? renamex_np(temporary, final, UInt32(RENAME_EXCL)) : rename(temporary, final)) == 0 else {
                throw POSIXFailure("The test file could not be renamed")
            }
        }
        let flush = now()
        _ = sync_volume_np(written, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT)
        create += now() - flush
        let rate = Double(count * size) / create
        emit(.smallFiles, Self.smallFilesShare / 2, rate)

        // Those files are still in the system cache, so reading them would not measure the disk. Read an uncached set instead.
        try makeFolder(cold)
        _ = try timed(count, size: size) { [self] i, buffer in
            let fd = try openDirect("\(cold)/\(i)", O_CREAT | O_WRONLY | O_EXCL)
            defer { close(fd) }
            try writeFully(fd, buffer.ptr, size)
        }
        _ = sync_volume_np(cold, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT)
        let read = try timed(count, size: size) { i, buffer in
            let fd = open("\(cold)/\(i)", O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { throw POSIXFailure("The test file could not be opened") }
            defer { close(fd) }
            _ = fcntl(fd, F_NOCACHE, 1)
            _ = try readUpTo(fd, buffer.ptr, size)
        }
        result.withLock {
            $0.createOverhead = max(1e-6, create / Double(count) - Double(size) / $0.seqWrite)
            $0.openOverhead = max(1e-6, read / Double(count) - Double(size) / $0.seqRead)
            $0.smallFilesPerSecond = Double(count) / create
        }
        emit(.smallFiles, Self.smallFilesShare, rate)
        return rate
    }
}
