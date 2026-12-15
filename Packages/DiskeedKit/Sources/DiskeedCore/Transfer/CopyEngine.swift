import CryptoKit
import Foundation

public final class CopyEngine: @unchecked Sendable {
    public static let smallWorkers = 8
    static let smallLimit: Int64 = 1 << 20
    /// Smaller files are copied by several workers in parallel, larger ones by a reader and a writer.
    static let pooledLimit: Int64 = 64 << 20
    static let pooledBuffer = 8 << 20
    static let partSuffix = ".diskeed-part"
    /// Large blocks are faster than small ones on external SSDs.
    private static let chunk = 16 << 20

    public let plan: CopyPlan
    private let policy: ConflictPolicy
    private let verify: Bool
    /// Leaves out metadata that the destination could only store in ._ files.
    private let omitsMetadata: Bool
    /// The destination stores metadata in ._ files.
    private let splitsMetadata: Bool
    /// See Network volumes in docs/ARCHITECTURE.md for what differs there.
    private let isNetwork: Bool
    private let isSMB: Bool
    private let renamesExclusively: Bool
    private let copiesOnServer: Bool
    /// Many SMB servers accept permissions without storing them. Nil until the first file shows it.
    private let keepsPermissions = Locked<Bool?>(nil)
    private let state = Locked(TransferStatus())
    private let cancelFlag = Locked(false)
    private let pause = NSCondition()
    private var isPaused = false
    private var pausedTotal = 0.0, pausedSince = 0.0
    private var startTime = 0.0
    private let checks = Locked<[(path: String, digest: Data, size: Int64)]>([])

    private struct Cancelled: Error {}

    /// - Parameters:
    ///   - metadataFiles: Whether ._ files may be created on volumes without extended attributes. Other volumes are not affected.
    ///   - resuming: Folders that an unfinished copy created. Their times and permissions are restored as well.
    public init(
        plan: CopyPlan, policy: ConflictPolicy = .smart, verify: Bool = false, metadataFiles: Bool = true, resuming: Set<String> = []
    ) {
        self.plan = plan; self.policy = policy; self.verify = verify
        splitsMetadata = !supportsExtendedAttributes(plan.destination)
        omitsMetadata = !metadataFiles && splitsMetadata
        isNetwork = plan.targetVolume?.kind == .network
        isSMB = plan.targetVolume?.fileSystem == "smbfs"
        renamesExclusively = volumeSupports(VOL_CAP_INT_RENAME_EXCL, plan.destination) ?? true
        // Verification needs the data of the source, so it has to come to this Mac anyway.
        copiesOnServer = !verify && ServerCopy.isAvailable(from: plan.sourceVolume, to: plan.targetVolume, plan.destination)
        created = Locked(resuming)
    }

    public var status: TransferStatus { state.current }
    public func cancel() { cancelFlag.withLock { $0 = true }; setPaused(false) }
    public func setPaused(_ p: Bool) {
        pause.lock()
        if p != isPaused, startTime > 0 || !p {
            if p { pausedSince = now() } else { pausedTotal += now() - pausedSince }
            isPaused = p
        }
        pause.broadcast(); pause.unlock()
        state.withLock { $0.paused = p }
    }

    private func gate() throws {
        pause.lock()
        while isPaused { pause.wait() }
        pause.unlock()
        if cancelFlag.current { throw Cancelled() }
    }
    private func activeTime() -> Double {
        pause.lock(); defer { pause.unlock() }
        return (isPaused ? pausedSince : now()) - startTime - pausedTotal
    }

    /// Blocks until the copy ends, so call it on a background thread.
    @discardableResult
    public func run() -> TransferStatus {
        pause.lock(); startTime = now(); pause.unlock()
        state.withLock {
            $0.bytesTotal = plan.totalBytes; $0.filesTotal = plan.files.count
        }
        let sleep = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Copying files")
        defer { ProcessInfo.processInfo.endActivity(sleep) }

        let ticker = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "diskeed.ticker"))
        var last = (t: 0.0, b: Int64(0), f: 0)
        ticker.schedule(deadline: .now() + 0.5, repeating: 0.5)
        ticker.setEventHandler { [self] in
            let t = activeTime()
            state.withLock { s in
                guard s.isActive else { return }
                s.elapsed = t
                let dt = t - last.t
                guard dt > 0.05 else { s.rate = 0; return }
                let b = s.phase == .verifying ? s.verifyBytes : s.written
                if b < last.b { last = (t, b, s.filesDone); return }
                let r = Double(b - last.b) / dt
                s.rate = s.rate == 0 ? r : s.rate * 0.5 + r * 0.5
                if s.phase == .copying {
                    s.copyElapsed = t
                    s.samples.append(TransferSample(time: t, rate: r, filesPerSecond: Double(s.filesDone - last.f) / dt))
                    // Thin out the samples of a long copy to limit the chart.
                    if s.samples.count > 2400 { s.samples = s.samples.enumerated().filter { $0.offset % 2 == 0 }.map(\.element) }
                }
                last = (t, b, s.filesDone)
            }
        }
        ticker.resume()
        defer { ticker.cancel() }

        do {
            state.withLock { $0.phase = .preparing }
            try makeDirectories()
            state.withLock { $0.phase = .copying }
            // Keep the folder order. A mix of small and large files makes the speed and the remaining time representative.
            try copyPooled(plan.files.filter { $0.size < Self.pooledLimit })
            let big = plan.files.filter { $0.size >= Self.pooledLimit }
            if !big.isEmpty {
                let buffers = (0..<4).map { _ in AlignedBuffer(Self.chunk) }
                for f in big { try gate(); try copy(f, buffers) }
            }
            finishDirectories()
            state.withLock {
                $0.phase = .flushing; $0.rate = 0; $0.currentFile = ""
            }
            _ = sync_volume_np(plan.destination, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT)
            let t = activeTime()
            state.withLock { $0.copyElapsed = t }
            if verify { try verifyAll() }
            state.withLock { $0.phase = .finished }
        } catch is Cancelled {
            state.withLock { $0.phase = .cancelled }
        } catch {
            state.withLock {
                $0.phase = .failed; $0.fatal = error.localizedDescription
            }
        }
        let t = activeTime()
        state.withLock {
            $0.elapsed = t; $0.rate = 0; $0.currentFile = ""
            if $0.copyElapsed == 0 { $0.copyElapsed = t }
        }
        return state.current
    }

    /// The path of an item at the destination.
    private func target(_ relative: String) -> String {
        let path = plan.destination + "/" + relative
        return isSMB ? listedForm(path) : path
    }

    // MARK: Folders

    private func makeDirectories() throws {
        for d in plan.directories {
            try gate()
            let path = target(d.relative)
            if mkdir(path, 0o700) == 0 { created.withLock { _ = $0.insert(d.relative) }; continue }
            let code = errno
            var st = stat()
            if code == EEXIST, lstat(path, &st) == 0 {
                if st.st_mode & S_IFMT == S_IFDIR { continue }
                // Never write through a symbolic link. It may lead back to the source, which overwriting would then change.
                if st.st_mode & S_IFMT == S_IFLNK {
                    throw POSIXFailure("The destination has a symbolic link at “\(d.relative)”", code: EEXIST)
                }
            }
            throw POSIXFailure("The folder “\(d.relative)” could not be created", code: code)
        }
    }
    private let created: Locked<Set<String>>
    /// Folders created by this copy. Pass them to the next one as `resuming` if this one did not finish.
    public var createdDirectories: Set<String> { created.current }

    /// Sets the times and permissions of new folders once their content is complete, deepest first. Existing folders stay as they are.
    private func finishDirectories() {
        let mine = created.current
        // A source can contain a file with such a name, which must stay.
        let copied =
            splitsMetadata ? Set(plan.files.lazy.map(\.relative).filter { $0.hasPrefix("._") || $0.contains("/._") }) : []
        for d in plan.directories.reversed() where mine.contains(d.relative) {
            defer {
                let sidecar = Self.sidecar(of: d.relative)
                if splitsMetadata, !copied.contains(sidecar), CopyPlanner.isAppleDouble(target(sidecar)) {
                    removeUselessSidecar(of: target(d.relative))
                }
            }
            let src = open(d.source, O_RDONLY | O_CLOEXEC), dst = open(target(d.relative), O_RDONLY | O_CLOEXEC)
            defer { if src >= 0 { close(src) }; if dst >= 0 { close(dst) } }
            var st = stat()
            if src >= 0, dst >= 0, fstat(src, &st) == 0, copyPlainMetadata(src, dst, st) { continue }
            let r = copyfile(d.source, target(d.relative), nil, copyfile_flags_t(COPYFILE_METADATA))
            if r != 0 {
                chmod(target(d.relative), 0o755)
                state.withLock { $0.metadataWarnings += 1 }
            }
        }
    }

    // MARK: Files

    /// The ._ file in which macOS keeps the metadata of an item on volumes without extended attributes.
    private static func sidecar(of path: String) -> String {
        let ns = path as NSString
        return (ns.deletingLastPathComponent as NSString).appendingPathComponent("._" + ns.lastPathComponent)
    }

    /// Removes the ._ file of an item if nothing in it is worth keeping, or if the user chose to leave out metadata.
    private func removeUselessSidecar(of path: String) {
        if splitsMetadata, omitsMetadata || !SplitMetadata.isWorthKeeping(path) { unlink(Self.sidecar(of: path)) }
    }

    private func copyPooled(_ files: [CopyItem]) throws {
        let workers = min(Self.smallWorkers, max(1, files.count))
        try runParallel(files.count, threads: workers, context: { [AlignedBuffer(Self.pooledBuffer)] }) { [self] i, buffer in
            try gate()
            try copy(files[i], buffer, workers: workers)
        }
    }

    private enum Target { case write(String, replace: Bool), skip }

    private func resolve(_ f: CopyItem) -> Target {
        let path = target(f.relative)
        guard let e = DirEntry.stat(path) else { return .write(path, replace: false) }
        switch policy {
        case .skip: return .skip
        case .overwrite:
            return e.kind == .directory ? .write(Self.freeName(path), replace: false) : .write(path, replace: true)
        case .smart:
            // Times on FAT volumes have a resolution of two seconds.
            if e.kind == f.kind,
                f.kind == .symlink
                    ? Self.linkTarget(path) == Self.linkTarget(f.source)
                    : e.logical == f.size && abs(e.modified - f.modified) <= 2
            {
                return .skip
            }
            return .write(Self.freeName(path), replace: false)
        }
    }

    private static func linkTarget(_ path: String) -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: path) }

    static func freeName(_ path: String) -> String {
        let ns = path as NSString
        let dir = ns.deletingLastPathComponent, file = ns.lastPathComponent as NSString
        let ext = file.pathExtension, stem = file.deletingPathExtension
        var i = 2
        while true {
            let p = dir + "/" + stem + " \(i)" + (ext.isEmpty ? "" : "." + ext)
            var st = stat()
            if lstat(p, &st) != 0 { return p }
            i += 1
        }
    }

    private func copy(_ f: CopyItem, _ buffers: [AlignedBuffer], workers: Int = 1) throws {
        let began = now()
        state.withLock {
            $0.currentFile = f.relative; $0.currentSize = f.size
        }
        var temp: String?
        var counted: Int64 = 0
        do {
            guard case .write(let path, let replace) = resolve(f) else {
                state.withLock {
                    $0.skipped += 1; $0.filesDone += 1; $0.bytesDone += f.size
                }
                return
            }
            let ns = path as NSString
            // A temporary name of fixed length, since a long file name could exceed 255 bytes.
            let tmp = ns.deletingLastPathComponent + "/" + Self.temporaryName(network: isNetwork)
            temp = tmp
            var clone = false
            if f.kind == .symlink {
                var buf = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
                guard readlink(f.source, &buf, Int(PATH_MAX)) >= 0 else { throw POSIXFailure("The symbolic link could not be read") }
                guard symlink(buf, tmp) == 0 else { throw POSIXFailure("The symbolic link could not be created") }
            } else if plan.canClone, clonefile(f.source, tmp, UInt32(CLONE_NOFOLLOW)) == 0 {
                clone = true
            } else {
                let st = try copyData(f, tmp, path, buffers, &counted)
                // Some servers set the modification date when a written file is closed, so restore it afterwards.
                if isNetwork, !Self.setTimes(tmp, st) { state.withLock { $0.metadataWarnings += 1 } }
            }
            // macOS adds com.apple.provenance by itself. The temporary name is unique, so this ._ file belongs to this copy.
            removeUselessSidecar(of: tmp)
            if replace {
                guard rename(tmp, path) == 0 else { throw POSIXFailure("The existing file could not be replaced") }
            } else if !renamesExclusively || renamex_np(tmp, path, UInt32(RENAME_EXCL)) != 0 {
                guard !renamesExclusively || errno == ENOTSUP || errno == EINVAL else { throw POSIXFailure("The file could not be saved") }
                var st = stat()
                guard lstat(path, &st) != 0, rename(tmp, path) == 0 else { throw POSIXFailure("The file could not be saved", code: EEXIST) }
            }
            temp = nil
            // While renaming on a server, macOS can create a new ._ file with the old name. The metadata itself has moved by then.
            if isNetwork, splitsMetadata { unlink(Self.sidecar(of: tmp)) }
            let took = (now() - began) / Double(workers)
            state.withLock {
                $0.filesDone += 1
                if clone { $0.cloned += 1; $0.bytesDone += f.size }
                if f.kind == .file { $0.bucketSeconds[SizeHistogram.bucket(f.size)] += took }
            }
        } catch {
            if let t = temp {
                unlink(t)
                if splitsMetadata { unlink(Self.sidecar(of: t)) }
            }
            if error is Cancelled { throw error }
            // There is no point in going on with a full or disconnected disk.
            if let p = error as? POSIXFailure, Self.endsCopy(p.code, network: isNetwork || plan.sourceVolume?.kind == .network) { throw p }
            if access(plan.destination, F_OK) != 0 { throw POSIXFailure("The destination is no longer available") }
            state.withLock {
                $0.failures.append(Fmt.labeled(f.relative, error.localizedDescription))
                $0.filesDone += 1
                $0.bytesDone += max(0, f.size - counted)
            }
        }
    }

    /// SMB marks names that begin with a dot as hidden. Servers then refuse extended attributes, and renaming takes longer.
    static func temporaryName(network: Bool) -> String { (network ? "" : ".") + UUID().uuidString + partSuffix }

    /// Whether an error affects all following files as well.
    static func endsCopy(_ code: Int32, network: Bool) -> Bool {
        if [ENOSPC, EDQUOT, ENXIO, ENODEV, EROFS].contains(code) { return true }
        return network && [ENOTCONN, ETIMEDOUT, ECONNRESET, ECONNABORTED, EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH].contains(code)
    }

    /// Returns the state of the source, whose times the copy gets.
    private func copyData(
        _ f: CopyItem, _ tmp: String, _ final: String, _ buffers: [AlignedBuffer],
        _ counted: inout Int64
    ) throws -> stat {
        let src = open(f.source, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard src >= 0 else { throw POSIXFailure("The source file could not be opened") }
        defer { close(src) }
        let onServer = copiesOnServer && f.size >= Self.smallLimit && copyOnServer(f, tmp)
        if cancelFlag.current { throw Cancelled() }
        let dst = open(tmp, (onServer ? 0 : O_CREAT | O_EXCL) | O_WRONLY | O_CLOEXEC, 0o600)
        guard dst >= 0 else { throw POSIXFailure("The file could not be created") }
        var isOpen = true
        defer { if isOpen { close(dst) } }
        // Without the cache, a failed write to a server is reported at once and not only after the copy.
        if isNetwork { _ = fcntl(dst, F_NOCACHE, 1) }
        if f.size >= Self.smallLimit {
            // Larger files bypass the cache, so that the displayed speed is the speed of the disk.
            _ = fcntl(src, F_NOCACHE, 1); _ = fcntl(dst, F_NOCACHE, 1)
        }
        var hasher = verify ? SHA256() : nil
        var readTime = 0.0, total: Int64 = 0
        let writeTime = Locked(0.0)
        @Sendable func wrote(_ n: Int, _ t: Double) {
            writeTime.withLock { $0 += t }
            state.withLock {
                $0.written += Int64(n); $0.bytesDone += Int64(n)
            }
        }
        defer {
            counted = total
            let (r, w) = (readTime, writeTime.current)
            state.withLock {
                $0.readSeconds += r; $0.writeSeconds += w
            }
        }

        if onServer {
            total = f.size
        } else if buffers.count == 1 {
            while true {
                let t0 = now(), n = try readUpTo(src, buffers[0].ptr, buffers[0].size), t1 = now()
                readTime += t1 - t0
                if n == 0 { break }
                hasher?.update(bufferPointer: UnsafeRawBufferPointer(start: buffers[0].ptr, count: n))
                try writeFully(dst, buffers[0].ptr, n)
                total += Int64(n)
                wrote(n, now() - t1)
                if n < buffers[0].size { break }
                try gate()
            }
        } else {
            // One thread fills the buffers while another writes them.
            let free = DispatchSemaphore(value: buffers.count), ready = DispatchSemaphore(value: 0)
            let queue = Locked<[(Int, Int)]>([]), failure = Locked<Error?>(nil), written = Locked<Int64>(0)
            let done = DispatchSemaphore(value: 0)
            let writer = Thread {
                while true {
                    ready.wait()
                    let (i, n) = queue.withLock { $0.removeFirst() }
                    if n == 0 { break }
                    if failure.current == nil {
                        let t = now()
                        do {
                            try writeFully(dst, buffers[i].ptr, n)
                            written.withLock { $0 += Int64(n) }
                            wrote(n, now() - t)
                        } catch { failure.withLock { $0 = error } }
                    }
                    free.signal()
                }
                done.signal()
            }
            writer.qualityOfService = .userInitiated
            writer.start()
            var i = 0, stop: Error?
            while failure.current == nil {
                free.wait()
                do {
                    try gate()
                    let t = now(), n = try readUpTo(src, buffers[i].ptr, buffers[i].size)
                    readTime += now() - t
                    if n == 0 { free.signal(); break }
                    hasher?.update(bufferPointer: UnsafeRawBufferPointer(start: buffers[i].ptr, count: n))
                    queue.withLock { $0.append((i, n)) }
                    ready.signal()
                    i = (i + 1) % buffers.count
                    if n < buffers[0].size { break }
                } catch { stop = error; free.signal(); break }
            }
            queue.withLock { $0.append((0, 0)) }
            ready.signal(); done.wait()
            total = written.current
            if let e = stop ?? failure.current { throw e }
        }

        var st = stat()
        // Report a source that changed during the copy instead of leaving mixed content.
        guard fstat(src, &st) == 0, st.st_size == total,
            abs(Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9 - f.modified) < 0.001
        else {
            throw POSIXFailure("The source file changed while it was copied", code: EBUSY)
        }
        if copyPlainMetadata(src, dst, st) {
        } else if fcopyfile(src, dst, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 {
            // fcopyfile does not keep the creation date.
            _ = Self.setTimes(dst, st)
        } else {
            var times = [st.st_atimespec, st.st_mtimespec]
            futimens(dst, &times)
            state.withLock { $0.metadataWarnings += 1 }
        }
        isOpen = false
        // Network volumes may report a failed write only here.
        guard close(dst) == 0 else { throw POSIXFailure("Writing failed") }
        if let h = hasher { checks.withLock { $0.append((final, Data(h.finalize()), total)) } }
        return st
    }

    /// Returns false if the data still has to be copied through this Mac.
    private func copyOnServer(_ f: CopyItem, _ tmp: String) -> Bool {
        var reported: Int64 = 0
        func report(_ size: Int64) {
            let n = size - reported
            reported = size
            state.withLock {
                $0.written += n; $0.bytesDone += n
            }
        }
        let ok = ServerCopy.copy(f.source, to: tmp, size: f.size, isCancelled: { cancelFlag.current }, progress: report)
        if ok { state.withLock { $0.copiedOnServer += 1 } } else { report(0); unlink(tmp) }
        return ok
    }

    /// Sets only times and permissions, which is enough for a file without other metadata.
    ///
    /// fcopyfile also copies com.apple.provenance, which macOS adds by itself. On exFAT this writes a ._ file per file and
    /// halves the speed of small files. Returns false for other extended attributes, ACLs, flags or owners, which need fcopyfile.
    private func copyPlainMetadata(_ src: Int32, _ dst: Int32, _ st: stat) -> Bool {
        if omitsMetadata { return Self.setTimes(dst, st) }
        guard st.st_flags == 0 else { return false }
        var names = [CChar](repeating: 0, count: 1024)
        let n = flistxattr(src, &names, names.count, 0)
        guard n >= 0 else { return false }
        if n > 0,
            names[0..<n].split(separator: 0).contains(where: {
                String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self) != "com.apple.provenance"
            })
        {
            return false
        }
        if let acl = acl_get_fd(src) { acl_free(UnsafeMutableRawPointer(acl)); return false }
        if isSMB {
            // The server decides about the owner.
            setPermissions(dst, st)
        } else if !["exfat", "msdos"].contains(plan.targetVolume?.fileSystem ?? "") {  // FAT has neither owners nor permissions.
            var d = stat()
            guard fstat(dst, &d) == 0, d.st_uid == st.st_uid, d.st_gid == st.st_gid else { return false }
            if d.st_mode & 0o7777 != st.st_mode & 0o7777, fchmod(dst, st.st_mode & 0o7777) != 0 { return false }
        }
        return Self.setTimes(dst, st)
    }

    /// Stops trying once the server has shown that it does not store permissions, since every attempt takes time.
    private func setPermissions(_ fd: Int32, _ st: stat) {
        let mode = st.st_mode & 0o7777
        var d = stat()
        guard keepsPermissions.current != false, fstat(fd, &d) == 0, d.st_mode & 0o7777 != mode else { return }
        let kept = fchmod(fd, mode) == 0 && fstat(fd, &d) == 0 && d.st_mode & 0o7777 == mode
        keepsPermissions.withLock { $0 = $0 ?? kept }
    }

    private static func setTimes(_ fd: Int32, _ st: stat) -> Bool {
        setTimes(st) { fsetattrlist(fd, &$0, &$1, $2, 0) }
    }
    private static func setTimes(_ path: String, _ st: stat) -> Bool {
        setTimes(st) { setattrlist(path, &$0, &$1, $2, UInt32(FSOPT_NOFOLLOW)) }
    }
    private static func setTimes(_ st: stat, _ set: (inout attrlist, inout [timespec], Int) -> Int32) -> Bool {
        var list = attrlist()
        list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_CRTIME) | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_ACCTIME)
        var times = [st.st_birthtimespec, st.st_mtimespec, st.st_atimespec]
        return set(&list, &times, MemoryLayout<timespec>.stride * 3) == 0
    }

    // MARK: Verification

    private func verifyAll() throws {
        let list = checks.current
        state.withLock {
            $0.phase = .verifying; $0.verifyBytes = 0; $0.rate = 0
        }
        let buf = AlignedBuffer(Self.chunk)
        for c in list {
            try gate()
            state.withLock {
                $0.currentFile = (c.path as NSString).lastPathComponent; $0.currentSize = c.size
            }
            var ok = false
            let fd = open(c.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            if fd >= 0 {
                defer { close(fd) }
                _ = fcntl(fd, F_NOCACHE, 1)
                var h = SHA256()
                do {
                    while true {
                        try gate()
                        let n = try readUpTo(fd, buf.ptr, buf.size)
                        if n == 0 { break }
                        h.update(bufferPointer: UnsafeRawBufferPointer(start: buf.ptr, count: n))
                        state.withLock { $0.verifyBytes += Int64(n) }
                    }
                    ok = Data(h.finalize()) == c.digest
                } catch is Cancelled { throw Cancelled() } catch { ok = false }
            }
            state.withLock {
                if ok {
                    $0.verified += 1
                } else {
                    $0.failures.append(Fmt.labeled((c.path as NSString).lastPathComponent, localized("the copy differs from the source")))
                }
            }
        }
    }
}
