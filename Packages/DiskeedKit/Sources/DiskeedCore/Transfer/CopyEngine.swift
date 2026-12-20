import CryptoKit
import Foundation

public final class CopyEngine: @unchecked Sendable {
    public static let smallWorkers = 8
    static let smallLimit: Int64 = 1 << 20
    /// Smaller files are copied by several workers in parallel, larger ones by a reader and a writer.
    static let pooledLimit: Int64 = 64 << 20
    static let pooledBuffer = 8 << 20
    static let partSuffix = ".diskeed-part"
    /// Only marked parts that can be locked are eligible for cleanup.
    static let stalePartAge = 3600.0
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
    private let copiesOnServer: Bool
    /// Learn unsupported operations once per job, rather than sending two failed requests for each file.
    enum Publication { case exclusive, hardLink, reservation }
    private let publication = Locked(Publication.exclusive)
    private var freshFolder: String?
    /// Many SMB servers accept permissions without storing them. Nil until the first file shows it.
    private let keepsPermissions = Locked<Bool?>(nil)
    private let state = Locked(TransferStatus())
    private let cancelFlag = Locked(false)
    /// Guards the four values that follow.
    private let pause = NSCondition()
    private var isPaused = false
    private var pausedTotal = 0.0, pausedSince = 0.0
    private var startTime = 0.0
    private enum Reference: Sendable {
        case streamed(Data)
        case cloned(String)
    }
    private let checks = Locked<[(path: String, reference: Reference, size: Int64)]>([])
    private let verifiedDigests = Locked<[(path: String, digest: Data)]>([])
    private let created: Locked<Set<String>>
    /// Folders that could not be created, each with a slash at the end. Their content is left out.
    private let blocked = Locked<[String]>([])
    /// The temporary names of the large files of this plan. See `partName`.
    private let resumable: Set<String>
    /// The names that the items of this copy took at the destination, as hashes of the form in which the volume compares
    /// names. Two items never get the same one, even if their names differ only in case on a volume that ignores it.
    private let claimed = Locked<Set<Int>>([])
    private let ignoresCase: Bool
    /// The flags of a locked file. An item that has one can be neither renamed nor removed.
    private static let lockFlags = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)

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
        isSMB = plan.targetVolume?.isSMB == true
        ignoresCase = volumeIsCaseSensitive(plan.destination) == false
        // Verification needs the data of the source, so it has to come to this Mac anyway.
        copiesOnServer = !verify && ServerCopy.isAvailable(from: plan.sourceVolume, to: plan.targetVolume, plan.destination)
        created = Locked(resuming)
        let network = isNetwork
        resumable =
            copiesOnServer || plan.mayClone
            ? []
            : Set(plan.files.lazy.filter { $0.kind == .file && $0.size >= Self.pooledLimit }.map { Self.partName($0, network: network) })
    }

    public var status: TransferStatus { state.current }
    public func cancel() { cancelFlag.withLock { $0 = true }; setPaused(false) }
    /// A copy that has not started cannot be paused, and neither can one that was canceled: its workers would wait forever.
    public func setPaused(_ p: Bool) {
        pause.lock()
        let changes = p != isPaused && (!p || startTime > 0 && !cancelFlag.current)
        if changes {
            if p { pausedSince = now() } else { pausedTotal += now() - pausedSince }
            isPaused = p
        }
        pause.broadcast(); pause.unlock()
        if changes { state.withLock { $0.paused = p } }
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
            $0.bytesTotal = plan.totalBytes; $0.filesTotal = plan.files.count; $0.foldersTotal = plan.directories.count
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
                if b != last.b || s.filesDone != last.f { s.lastProgress = t }
                if b < last.b { last = (t, b, s.filesDone); return }
                let r = Double(b - last.b) / dt
                s.rate = s.rate == 0 ? r : s.rate * 0.5 + r * 0.5
                // Creating the folders belongs to the time of the copy.
                if s.phase == .preparing || s.phase == .copying { s.copyElapsed = t }
                if s.phase == .copying {
                    s.samples.append(TransferSample(time: t, rate: r, filesPerSecond: Double(s.filesDone - last.f) / dt))
                    if s.samples.count > 2400 { s.samples = s.samples.halved() }
                }
                last = (t, b, s.filesDone)
            }
        }
        ticker.resume()
        defer { ticker.cancel() }

        do {
            let access = try PathAccess.acquire(plan.sources + [plan.destination])
            defer { access.release() }
            state.withLock { $0.phase = .preparing }
            try makeDirectories()
            let began = activeTime()
            state.withLock {
                $0.phase = .copying; $0.lastProgress = began
            }
            // Smaller files first, and by several workers. Large ones follow one at a time.
            var pooled = plan.files.filter { $0.size < Self.pooledLimit }
            if isSMB, plan.sourceVolume?.rotational != true, pooled.count > 12, pooled.allSatisfy({ $0.size < Self.smallLimit }) {
                try SMBQueue.interleave(&pooled, check: gate)
            }
            try copyPooled(pooled)
            let big = plan.files.filter { $0.size >= Self.pooledLimit }
            if !big.isEmpty {
                let buffers = (0..<4).map { _ in AlignedBuffer(Self.chunk) }
                for f in big { try gate(); try copy(f, buffers) }
            }
            finishDirectories()
            state.withLock {
                $0.phase = .flushing; $0.rate = 0; $0.currentFile = ""
            }
            try synchronize()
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

    /// Not every volume can synchronize, so only errors that mean lost data end the copy.
    private func synchronize() throws {
        guard sync_volume_np(plan.destination, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT) != 0 else { return }
        let code = errno
        if code == EIO || Self.endsCopy(code, network: isNetwork) || access(plan.destination, F_OK) != 0 {
            throw POSIXFailure("The data could not be written to the disk", code: code)
        }
    }

    // MARK: Folders

    private func makeDirectories() throws {
        removeStaleParts(in: plan.destination)
        for d in plan.directories {
            try gate()
            defer { state.withLock { $0.foldersDone += 1 } }
            if isBlocked(d.relative) { continue }
            let path = target(d.relative)
            if mkdir(path, 0o700) == 0 {
                if isSMB && plan.directories.count == 1 { freshFolder = path }
                created.withLock { _ = $0.insert(d.relative) }
                continue
            }
            let code = errno
            var st = stat()
            if code == EEXIST, lstat(path, &st) == 0 {
                if st.st_mode & S_IFMT == S_IFDIR { removeStaleParts(in: path); continue }
                // Never write through a symbolic link. It may lead back to the source, which overwriting would then change.
                if st.st_mode & S_IFMT == S_IFLNK {
                    throw POSIXFailure("The destination has a symbolic link at “\(d.relative)”", code: EEXIST)
                }
                // Another item has the name of the folder. It stays, and the rest of the copy goes on.
                blocked.withLock { $0.append(d.relative + "/") }
                state.withLock { $0.failures.append(Fmt.labeled(d.relative, localized("an item with this name is not a folder"))) }
                continue
            }
            if Self.endsCopy(code, network: isNetwork) || access(plan.destination, F_OK) != 0 {
                throw POSIXFailure("The folder “\(d.relative)” could not be created", code: code)
            }
            blocked.withLock { $0.append(d.relative + "/") }
            state.withLock {
                $0.failures.append(
                    Fmt.labeled(d.relative, POSIXFailure("The folder could not be created", code: code).localizedDescription))
            }
        }
    }

    private func isBlocked(_ relative: String) -> Bool {
        let list = blocked.current
        return !list.isEmpty && list.contains { relative.hasPrefix($0) }
    }

    /// Removes what an interrupted copy left in a folder: its temporary files, and their ._ files.
    private func removeStaleParts(in folder: String) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return }
        // The part of a large file of this copy is not removed: the copy continues it.
        for name in names where Self.isPart(name) && !resumable.contains(name) {
            let path = folder + "/" + name
            discardPart(path, staleOnly: true)
        }
    }

    private func discardPart(_ path: String, staleOnly: Bool) {
        guard !PathAccess.overlaps(path, plan.sources), let fd = Self.openPart(path, create: false) else { return }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0,
            !staleOnly || Date().timeIntervalSince1970 - Double(st.st_mtimespec.tv_sec) >= Self.stalePartAge,
            matchesSingleFile(fd, path)
        else { return }
        removeTemporary(path)
    }

    /// Whether a name is one that `temporaryName` creates.
    static func isPart(_ name: String) -> Bool {
        guard name.hasSuffix(partSuffix) else { return false }
        let id = name.dropLast(partSuffix.count)
        return UUID(uuidString: String(id.hasPrefix(".") ? id.dropFirst() : id)) != nil
    }

    /// Folders created by this copy. Pass them to the next one as `resuming` if this one did not finish.
    public var createdDirectories: Set<String> { created.current }

    /// Sets the times and permissions of new folders once their content is complete, deepest first. Existing folders stay as they are.
    private func finishDirectories() {
        let mine = created.current
        // A source can contain a file with such a name, which must stay.
        let copied =
            splitsMetadata ? Set(plan.files.lazy.map(\.relative).filter { $0.hasPrefix("._") || $0.contains("/._") }) : []
        let todo = plan.directories.reversed().filter { mine.contains($0.relative) }
        state.withLock {
            $0.foldersToFinish = todo.count; $0.currentFile = ""; $0.isDownloading = false
        }
        for d in todo {
            defer {
                state.withLock { $0.foldersFinished += 1 }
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

    private func singleSMBParent(_ files: [CopyItem]) throws -> Bool {
        guard isSMB, files.count >= 128 else { return false }
        let parent = (files[0].relative as NSString).deletingLastPathComponent
        for (index, item) in files.enumerated() {
            if index % 4096 == 0 { try gate() }
            guard item.kind == .file, item.size < Self.smallLimit,
                (item.relative as NSString).deletingLastPathComponent == parent
            else { return false }
        }
        return true
    }

    private func staging(_ files: [CopyItem]) -> [SMBStaging] {
        guard let parent = freshFolder, !splitsMetadata, plan.sources.count == 1,
            files.count == plan.files.count, policy == .smart, !plan.mayClone,
            (target(files[0].relative) as NSString).deletingLastPathComponent == parent,
            parent.utf8.count + 128 < Int(PATH_MAX)
        else { return [] }
        let dirs = SMBStaging.prepare(in: parent)
        guard let first = dirs.first else { return [] }
        // Test cross-directory publication before routing any user data through these folders.
        let src = first.path + "/" + Self.temporaryName(network: true)
        let dst = parent + "/" + Self.temporaryName(network: true)
        let fd = open(src, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd >= 0 {
            defer { close(fd) }
            do {
                try Self.publish(src, to: dst, learned: publication)
                if matchesSingleFile(fd, dst, requireEmpty: true), unlink(dst) == 0 { return dirs }
            } catch {
                if matchesSingleFile(fd, src, requireEmpty: true) { unlink(src) }
            }
        }
        dirs.forEach { $0.removeIfEmpty() }
        return []
    }

    private func copyPooled(_ files: [CopyItem]) throws {
        guard !files.isEmpty else { return }
        let network = isNetwork || plan.sourceVolume?.kind == .network
        let rotational = plan.sourceVolume?.rotational == true || plan.targetVolume?.rotational == true
        let flat = rotational ? false : try singleSMBParent(files)
        let dirs = flat ? staging(files) : []
        defer { dirs.forEach { $0.removeIfEmpty() } }
        var depth = SMBDepth()
        var policy = WorkerPolicy(network: network, rotational: rotational, sameDisk: plan.sameDisk)
        var offset = 0
        let window = network ? 48 : 128
        let probe = files.count >= window * 3 && !plan.mayClone
        while offset < files.count {
            try gate()
            let remaining = files.count - offset
            let length = flat ? min(64, remaining) : (probe && !policy.settled ? window : remaining)
            let stages = dirs.allSatisfy { $0.isOriginal } ? dirs : []
            let timings = flat ? Locked((count: 0, total: 0.0)) : nil
            let start = offset, workers = min(flat ? depth.workers : policy.workers, length)
            let batch = files[start..<(start + length)]
            let maxSize = batch.lazy.map(\.size).max() ?? 0
            let bufferSize = min(Self.pooledBuffer, max(64 << 10, Int(maxSize)))
            let before = activeTime(), failures = state.current.failures.count
            try runParallel(length, threads: workers, context: { [AlignedBuffer(bufferSize)] }) { [self] i, buffer in
                try gate()
                try copy(
                    files[start + i], buffer, workers: workers, staging: stages.isEmpty ? nil : stages[i % stages.count].path,
                    timings: timings)
            }
            offset += length
            if let samples = timings?.current {
                depth.observe(
                    seconds: activeTime() - before, count: samples.count, latency: samples.total / Double(max(1, samples.count)),
                    failures: state.current.failures.count - failures)
            } else if offset < files.count {
                policy.observe(
                    seconds: activeTime() - before, files: length, bytes: batch.reduce(0) { $0 + $1.size },
                    failures: state.current.failures.count - failures)
            }
        }
    }

    private enum Target { case write(String, replace: Bool), skip }

    /// Decides where an item goes. Every name that is written or skipped is claimed for this item.
    private func resolve(_ f: CopyItem) throws -> Target {
        let path = target(f.relative)
        // Without the claim, another item of this copy has the name, which only differs in a way that the volume ignores.
        // Both are kept, whatever the choice for existing files.
        if claim(path) {
            guard let e = DirEntry.stat(path) else { return .write(path, replace: false) }
            switch policy {
            case .skip: return .skip
            case .overwrite: if e.kind != .directory { return .write(path, replace: true) }
            case .smart: if try isSame(e, f, at: path) { return .skip }
            }
        }
        var number = 2
        while true {
            let p = Self.numberedName(path, number)
            number += 1
            guard let e = DirEntry.stat(p) else {
                if claim(p) { return .write(p, replace: false) }
                continue
            }
            // An earlier run of this copy saved the item under this name, so a repeated copy does not add another one.
            if try isSame(e, f, at: p), claim(p) { return policy == .overwrite ? .write(p, replace: true) : .skip }
        }
    }

    /// Whether an existing item counts as the copy of a source item: matching metadata and bytes, or the same link target.
    private func isSame(_ e: DirEntry, _ f: CopyItem, at path: String) throws -> Bool {
        guard e.kind == f.kind else { return false }
        if f.kind == .symlink { return linkTarget(path).map { $0 == linkTarget(f.source) } ?? false }
        // Times on FAT volumes have a resolution of two seconds.
        guard e.logical == f.size, abs(e.modified - f.modified) <= 2 else { return false }
        return try Self.equalContents(f.source, path, size: f.size, check: gate)
    }

    /// A matching timestamp is only a filter. In particular, two writes on FAT can share a timestamp.
    static func equalContents(_ source: String, _ target: String, size: Int64, check: () throws -> Void) throws -> Bool {
        let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        let a = open(source, flags)
        guard a >= 0 else { return false }
        defer { close(a) }
        let b = open(target, flags)
        guard b >= 0 else { return false }
        defer { close(b) }
        var left = stat(), right = stat()
        guard fstat(a, &left) == 0, fstat(b, &right) == 0,
            left.st_mode & S_IFMT == S_IFREG, right.st_mode & S_IFMT == S_IFREG,
            left.st_size == size, right.st_size == size
        else { return false }
        let n = Int(min(max(1, size), 1 << 20))
        let x = AlignedBuffer(n), y = AlignedBuffer(n)
        var remaining = size
        while remaining > 0 {
            try check()
            let count = min(n, Int(remaining))
            guard (try? readUpTo(a, x.ptr, count)) == count, (try? readUpTo(b, y.ptr, count)) == count,
                memcmp(x.ptr, y.ptr, count) == 0
            else { return false }
            remaining -= Int64(count)
        }
        func unchanged(_ fd: Int32, _ old: stat) -> Bool {
            var st = stat()
            return fstat(fd, &st) == 0 && st.st_size == old.st_size && st.st_mtimespec.tv_sec == old.st_mtimespec.tv_sec
                && st.st_mtimespec.tv_nsec == old.st_mtimespec.tv_nsec
        }
        return unchanged(a, left) && unchanged(b, right)
    }

    /// Takes a name at the destination for one item. False if another item of this copy has it.
    private func claim(_ path: String) -> Bool {
        let key = Self.nameKey(path, ignoresCase: ignoresCase)
        return claimed.withLock { $0.insert(key).inserted }
    }

    /// A hash of the form in which a volume compares names. Volumes of macOS treat composed and decomposed accents alike.
    /// Two names with the same hash only cost one of them a number.
    static func nameKey(_ path: String, ignoresCase: Bool) -> Int {
        (ignoresCase ? path.lowercased() : path).decomposedStringWithCanonicalMapping.hashValue
    }

    /// The name with a number, such as “a 2.txt” for “a.txt”.
    static func numberedName(_ path: String, _ number: Int) -> String {
        let ns = path as NSString
        let dir = ns.deletingLastPathComponent, file = ns.lastPathComponent as NSString
        let ext = file.pathExtension, stem = file.deletingPathExtension
        return dir + "/" + stem + " \(number)" + (ext.isEmpty ? "" : "." + ext)
    }

    /// Whether the data of a file is still in iCloud. Asking does not start the download.
    private static func isDataless(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_flags & UInt32(SF_DATALESS) != 0
    }

    /// Lifts the lock of an item, which could otherwise be neither renamed nor removed. Returns its flags if it had one.
    private static func unlock(_ path: String) -> UInt32? {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_flags & lockFlags != 0, lchflags(path, st.st_flags & ~lockFlags) == 0 else { return nil }
        return st.st_flags
    }

    /// Removes a temporary file with its ._ file.
    private func removeTemporary(_ path: String) {
        _ = Self.unlock(path)
        unlink(path)
        if splitsMetadata { unlink(Self.sidecar(of: path)) }
    }

    private func copy(
        _ f: CopyItem, _ buffers: [AlignedBuffer], workers: Int = 1, staging: String? = nil,
        timings: Locked<(count: Int, total: Double)>? = nil
    ) throws {
        let began = now()
        // Reading such a file waits for iCloud. Only plans that found one look, so other copies spend no time on it.
        let downloading = plan.datalessCount > 0 && f.kind == .file && Self.isDataless(f.source)
        state.withLock {
            $0.currentFile = f.relative; $0.currentSize = f.size; $0.isDownloading = downloading
        }
        var temp: String?
        var counted: Int64 = 0
        // The lock of a part is held until the file has its name. Otherwise another copy of the same file could open the part
        // in between and empty what is then renamed.
        var held: Int32 = -1
        defer { if held >= 0 { close(held) } }
        do {
            // The folder of the item could not be created, which is already reported.
            if isBlocked(f.relative) {
                state.withLock {
                    $0.filesDone += 1; $0.bytesDone += f.size
                }
                return
            }
            guard case .write(let path, let replace) = try resolve(f) else {
                // The file is there already, so what an interrupted copy wrote of it is of no use any more.
                if f.size >= Self.pooledLimit, !resumable.isEmpty {
                    let part = (target(f.relative) as NSString).deletingLastPathComponent + "/" + Self.partName(f, network: isNetwork)
                    discardPart(part, staleOnly: false)
                }
                state.withLock {
                    $0.skipped += 1; $0.filesDone += 1; $0.bytesDone += f.size
                }
                return
            }
            let ns = path as NSString
            // A temporary name of fixed length, since a long file name could exceed 255 bytes.
            var tmp = (staging ?? ns.deletingLastPathComponent) + "/" + Self.temporaryName(network: isNetwork)
            temp = tmp
            var clone = false
            var needsUnlock = true
            var digest: Data?
            if f.kind == .symlink {
                guard let to = linkTarget(f.source) else { throw POSIXFailure("The symbolic link could not be read") }
                guard symlink(to, tmp) == 0 else { throw POSIXFailure("The symbolic link could not be created") }
            } else if plan.mayClone, clonefile(f.source, tmp, UInt32(CLONE_NOFOLLOW)) == 0 {
                clone = true
            } else {
                // A large file gets a temporary name that the next copy finds again, so that it can continue this one.
                var part: Int32?
                if f.size >= Self.pooledLimit, !resumable.isEmpty {
                    let name = ns.deletingLastPathComponent + "/" + Self.partName(f, network: isNetwork)
                    var st = stat()
                    let available = lstat(name, &st) == 0 ? !PathAccess.overlaps(name, plan.sources) : errno == ENOENT
                    if available, let fd = Self.openPart(name) {
                        part = fd; tmp = name; temp = name
                        // A server may report a failed write only when the last descriptor is closed, so there is none to spare.
                        if !isNetwork { held = dup(fd) }
                    }
                }
                let st: stat
                (st, digest, needsUnlock) = try copyData(f, tmp, buffers, &counted, part: part)
                // Some servers set the modification date when a written file is closed, so restore it afterwards.
                if isNetwork, !Self.setTimes(tmp, st) { state.withLock { $0.metadataWarnings += 1 } }
            }
            if held >= 0, !matchesSingleFile(held, tmp) {
                throw POSIXFailure("The file could not be saved", code: ESTALE)
            }
            // macOS adds com.apple.provenance by itself. The temporary name is unique, so this ._ file belongs to this copy.
            removeUselessSidecar(of: tmp)
            // A locked source gives its lock to the copy, which could then not get its name. The lock follows afterwards.
            let lock = needsUnlock ? Self.unlock(tmp) : nil
            let publishing = timings == nil ? 0 : now()
            if replace {
                guard rename(tmp, path) == 0 else { throw POSIXFailure("The existing file could not be replaced") }
            } else {
                let method = publication.current
                if method == .reservation {
                    try Self.reserveAndPublish(tmp, to: path, network: isSMB)
                } else {
                    try Self.publish(tmp, to: path, tryRename: method == .exclusive, learned: publication)
                }
            }
            timings?.withLock {
                $0.count += 1; $0.total += now() - publishing
            }
            temp = nil
            if let lock, lchflags(path, lock) != 0 { state.withLock { $0.metadataWarnings += 1 } }
            // Only a file that has its final name can be verified.
            if let digest {
                checks.withLock { $0.append((path, .streamed(digest), counted)) }
            } else if clone && verify {
                checks.withLock { $0.append((path, .cloned(f.source), f.size)) }
            }
            // While renaming on a server, macOS can create a new ._ file with the old name. The metadata itself has moved by then.
            if isNetwork, splitsMetadata { unlink(Self.sidecar(of: tmp)) }
            let took = (now() - began) / Double(workers)
            state.withLock {
                $0.filesDone += 1
                if clone { $0.cloned += 1; $0.bytesDone += f.size }
                if f.kind == .file { $0.bucketSeconds[SizeHistogram.bucket(f.size)] += took }
            }
        } catch {
            if let temp, held < 0 || matchesSingleFile(held, temp) { removeTemporary(temp) }
            if error is Cancelled { throw error }
            // There is no point in going on with a full or disconnected disk.
            if let p = error as? POSIXFailure, Self.endsCopy(p.code, network: isNetwork || plan.sourceVolume?.kind == .network) { throw p }
            if access(plan.destination, F_OK) != 0 { throw POSIXFailure("The destination is no longer available") }
            if access(f.base.isEmpty ? "/" : f.base, F_OK) != 0 { throw POSIXFailure("The source is no longer available") }
            state.withLock {
                $0.failures.append(Fmt.labeled(f.relative, error.localizedDescription))
                $0.filesDone += 1
                $0.bytesDone += max(0, f.size - counted)
            }
        }
    }

    /// The temporary name of a large file. It follows from the item, its size and its modification time, so the next copy of
    /// the same file finds what an interrupted one wrote, and a changed file gets another name. It has the form of
    /// `temporaryName`, so `isPart` and the cleanup treat both alike.
    static func partName(_ f: CopyItem, network: Bool) -> String {
        let digest = Array(SHA256.hash(data: Data("\(f.source)|\(f.size)|\(f.modified)".utf8)).prefix(16))
        let id = digest.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        return (network ? "" : ".") + id.uuidString + partSuffix
    }

    /// Use an exclusive commit when another client might create the name during the copy.
    static func publish(
        _ tmp: String, to path: String, tryRename: Bool = true, learned: Locked<Publication>? = nil
    ) throws {
        if tryRename {
            if renamex_np(tmp, path, UInt32(RENAME_EXCL)) == 0 { return }
            guard errno == ENOTSUP || errno == EINVAL || errno == EOPNOTSUPP else { throw POSIXFailure("The file could not be saved") }
        }
        if link(tmp, path) != 0 {
            let code = errno
            guard [ENOTSUP, EOPNOTSUPP, EPERM].contains(code), let fs = fileSystemName(tmp),
                [FileSystem.exFAT, FileSystem.fat, FileSystem.smb].contains(fs)
            else {
                throw POSIXFailure("The file could not be saved", code: code)
            }
            try reserveAndPublish(tmp, to: path, network: fs == FileSystem.smb)
            learned?.withLock { $0 = .reservation }
            return
        }
        guard unlink(tmp) == 0 else { throw POSIXFailure("The file could not be saved") }
        learned?.withLock { $0 = .hardLink }
    }

    static func reserveAndPublish(_ tmp: String, to path: String, network: Bool = false) throws {
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXFailure("The file could not be saved") }
        defer { close(fd) }
        func ownsEmptyReservation() -> Bool {
            matchesSingleFile(fd, path, requireEmpty: true)
        }
        if network, flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            if ownsEmptyReservation() { unlink(path) }
            throw POSIXFailure("The file could not be saved", code: code)
        }
        guard ownsEmptyReservation() else { throw POSIXFailure("The file could not be saved", code: EEXIST) }
        if rename(tmp, path) != 0 {
            let code = errno
            if ownsEmptyReservation() { unlink(path) }
            throw POSIXFailure("The file could not be saved", code: code)
        }
    }

    private static let marker = "com.gicek.diskeed.partial"
    /// Only a locked, marked, singly linked file can be reused. Unsupported volumes use a fresh random name.
    static func openPart(_ path: String, create: Bool = true) -> Int32? {
        let flags = O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK
        var fd = create ? open(path, flags | O_CREAT | O_EXCL, 0o600) : -1
        let fresh = fd >= 0
        if !fresh {
            guard !create || errno == EEXIST else { return nil }
            fd = open(path, flags)
        }
        guard fd >= 0 else { return nil }
        var value: UInt8 = 1
        guard matchesSingleFile(fd, path) else { close(fd); return nil }
        if fresh {
            guard fsetxattr(fd, marker, &value, 1, 0, XATTR_CREATE) == 0 else {
                if matchesSingleFile(fd, path) { unlink(path) }
                close(fd); return nil
            }
        } else if fgetxattr(fd, marker, &value, 1, 0, 0) != 1 || value != 1 {
            close(fd); return nil
        }
        return fd
    }

    static func resumePoint(part: Int64, size: Int64) -> Int64 {
        let block = Int64(chunk)
        guard part >= 2 * block, part <= size else { return 0 }
        return (part / block - 1) * block
    }

    /// Whether the last block before `end` holds the same data in both files.
    private static func sameBlock(_ a: Int32, _ b: Int32, before end: Int64, _ buffers: [AlignedBuffer]) -> Bool {
        let n = chunk, offset = off_t(end) - off_t(n)
        guard buffers.count >= 2, offset >= 0 else { return false }
        func fill(_ fd: Int32, _ buffer: AlignedBuffer) -> Bool {
            var done = 0
            while done < n {
                let r = pread(fd, buffer.ptr + done, n - done, offset + off_t(done))
                if r < 0, errno == EINTR { continue }
                if r <= 0 { return false }
                done += r
            }
            return true
        }
        return fill(a, buffers[0]) && fill(b, buffers[1]) && memcmp(buffers[0].ptr, buffers[1].ptr, n) == 0
    }

    /// SMB marks names that begin with a dot as hidden. Servers then refuse extended attributes, and renaming takes longer.
    static func temporaryName(network: Bool) -> String { (network ? "" : ".") + UUID().uuidString + partSuffix }

    /// Whether an error affects all following files as well.
    static func endsCopy(_ code: Int32, network: Bool) -> Bool {
        if [ENOSPC, EDQUOT, ENXIO, ENODEV, EROFS].contains(code) { return true }
        return network && [ENOTCONN, ETIMEDOUT, ECONNRESET, ECONNABORTED, EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH].contains(code)
    }

    /// Returns the state of the source, whose times the copy gets, and the SHA-256 value of the data if the copy is verified.
    ///
    /// - Parameter part: The open temporary file of a large file, which may hold the beginning of the data already.
    private func copyData(
        _ f: CopyItem, _ tmp: String, _ buffers: [AlignedBuffer], _ counted: inout Int64, part: Int32? = nil
    ) throws -> (source: stat, digest: Data?, needsUnlock: Bool) {
        let src = open(f.source, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard src >= 0 else {
            let code = errno
            if let part { close(part) }
            throw POSIXFailure("The source file could not be opened", code: code)
        }
        defer { close(src) }
        let onServer = part == nil && copiesOnServer && f.size >= Self.smallLimit && copyOnServer(f, tmp)
        if cancelFlag.current {
            if let part { close(part) }
            throw Cancelled()
        }
        let dst = part ?? open(tmp, (onServer ? 0 : O_CREAT | O_EXCL) | O_WRONLY | O_CLOEXEC, 0o600)
        guard dst >= 0 else { throw POSIXFailure("The file could not be created") }
        var isOpen = true
        defer { if isOpen { close(dst) } }
        // Larger files bypass the cache, so that the displayed speed is the speed of the disk. On a server, every file does:
        // a failed write is then reported at once and not only after the copy.
        if f.size >= Self.smallLimit { _ = fcntl(src, F_NOCACHE, 1) }
        if f.size >= Self.smallLimit || isNetwork { _ = fcntl(dst, F_NOCACHE, 1) }
        var hasher = verify ? SHA256() : nil
        // What an interrupted copy wrote is kept if every retained block matches the source.
        var kept: Int64 = 0
        if part != nil {
            var existing = stat()
            if fstat(dst, &existing) == 0 {
                let point = Self.resumePoint(part: Int64(existing.st_size), size: f.size)
                var source = stat()
                guard fstat(src, &source) == 0, source.st_dev != existing.st_dev || source.st_ino != existing.st_ino else {
                    throw POSIXFailure("The file could not be created", code: EEXIST)
                }
                while kept < point {
                    try gate()
                    let end = kept + Int64(Self.chunk)
                    guard Self.sameBlock(src, dst, before: end, buffers) else {
                        kept = 0
                        hasher = verify ? SHA256() : nil
                        break
                    }
                    hasher?.update(bufferPointer: UnsafeRawBufferPointer(start: buffers[0].ptr, count: Self.chunk))
                    kept = end
                }
            }
            guard matchesSingleFile(dst, tmp), ftruncate(dst, off_t(kept)) == 0, lseek(dst, off_t(kept), SEEK_SET) == off_t(kept) else {
                throw POSIXFailure("The file could not be created")
            }
        }
        var readTime = 0.0, total: Int64 = 0
        if kept > 0 {
            guard lseek(src, off_t(kept), SEEK_SET) == off_t(kept) else { throw POSIXFailure("Reading failed") }
            state.withLock {
                $0.resumed += kept; $0.bytesDone += kept
            }
        }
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
            total = kept + written.current
            if let e = stop ?? failure.current { throw e }
        }

        var st = stat()
        // Report a source that changed during the copy instead of leaving mixed content.
        guard fstat(src, &st) == 0, st.st_size == total,
            abs(Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9 - f.modified) < 0.001
        else {
            throw POSIXFailure("The source file changed while it was copied", code: EBUSY)
        }
        if part != nil, fremovexattr(dst, Self.marker, 0) != 0 { throw POSIXFailure("The file could not be saved") }
        let plain = copyPlainMetadata(src, dst, st)
        if !plain {
            if fcopyfile(src, dst, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 {
                // fcopyfile does not keep the creation date.
                _ = Self.setTimes(dst, st)
            } else {
                var times = [st.st_atimespec, st.st_mtimespec]
                futimens(dst, &times)
                state.withLock { $0.metadataWarnings += 1 }
            }
        }
        isOpen = false
        // Network volumes may report a failed write only here.
        guard close(dst) == 0 else { throw POSIXFailure("Writing failed") }
        // A fresh SMB file with plain metadata receives no source flags. Avoid a remote lookup for locks.
        let needsUnlock = !isSMB || !plain || part != nil || onServer || st.st_flags & Self.lockFlags != 0 || st.st_mode & 0o200 == 0
        return (st, hasher.map { Data($0.finalize()) }, needsUnlock)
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
    /// When the user chose to leave out metadata, times and permissions are all that is copied.
    private func copyPlainMetadata(_ src: Int32, _ dst: Int32, _ st: stat) -> Bool {
        let complete = !omitsMetadata
        if complete {
            guard st.st_flags == 0, !SplitMetadata.isWorthKeeping(src) else { return false }
            if let acl = acl_get_fd(src) { acl_free(UnsafeMutableRawPointer(acl)); return false }
        }
        if isSMB {
            // The server decides about the owner.
            setPermissions(dst, st)
        } else if plan.targetVolume?.isFAT != true {  // FAT has neither owners nor permissions.
            var d = stat()
            let known = fstat(dst, &d) == 0
            if complete { guard known, d.st_uid == st.st_uid, d.st_gid == st.st_gid else { return false } }
            if known, d.st_mode & 0o7777 != st.st_mode & 0o7777, fchmod(dst, st.st_mode & 0o7777) != 0, complete { return false }
        }
        // SMB file times are set after close. A directory has no later step.
        if isSMB && st.st_mode & S_IFMT == S_IFREG { return true }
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

    /// The checksums of the files that this copy wrote and verified, with paths relative to the destination folder.
    public var checksums: ChecksumManifest {
        ChecksumManifest(
            verifiedDigests.current.map { .init(path: relative($0.path), digest: Verifier.hex($0.digest)) }.sorted { $0.path < $1.path })
    }

    /// The path of a written file below the destination folder.
    private func relative(_ path: String) -> String {
        let root = plan.destination.hasSuffix("/") ? plan.destination : plan.destination + "/"
        return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
    }

    private func verifyAll() throws {
        let list = checks.withLock { pending in
            defer { pending.removeAll() }
            return pending
        }
        let total = list.reduce(Int64(0)) { $0 + $1.size }
        state.withLock {
            $0.verificationTotal = total
            $0.phase = .verifying; $0.verifyBytes = 0; $0.rate = 0
        }
        guard !list.isEmpty else { return }
        let workers = isNetwork ? min(4, list.count) : 1
        try runParallel(list.count, threads: workers, context: { AlignedBuffer(workers == 1 ? Self.chunk : 4 << 20) }) {
            [self] index, buf in
            let c = list[index]
            try gate()
            let name = relative(c.path)
            state.withLock {
                $0.currentFile = name; $0.currentSize = c.size
            }
            do {
                let expected: Data
                switch c.reference {
                case .streamed(let digest): expected = digest
                case .cloned(let source):
                    expected = try Data(sha256(of: source, buf, follow: false) { [self] _ in try gate() })
                }
                let found = try sha256(of: c.path, buf, follow: false) { [self] n in
                    state.withLock { $0.verifyBytes += Int64(n) }
                    try gate()
                }
                if Data(found) == expected {
                    verifiedDigests.withLock { $0.append((c.path, expected)) }
                    state.withLock { $0.verified += 1 }
                } else {
                    state.withLock { $0.failures.append(Fmt.labeled(name, localized("the copy differs from the source"))) }
                }
            } catch let error as POSIXFailure {
                // A copy that cannot be read is not the same as one that differs, and a disk that is gone ends the verification.
                if Self.endsCopy(error.code, network: isNetwork) || access(plan.destination, F_OK) != 0 { throw error }
                state.withLock { $0.failures.append(Fmt.labeled(name, error.localizedDescription)) }
            }
        }
    }
}
