import Foundation

/// Deletes files and folders for good, without the Trash.
///
/// `prepare` lists every item once, so that the confirmation can name the count and the size. `run` then removes the
/// files with several threads and the folders after them, deepest first. Symbolic links are removed and never followed,
/// and a volume mounted inside a folder is left alone. A locked item is reported, not unlocked.
public final class Deleter: @unchecked Sendable {
    public struct Status: Sendable {
        public enum Phase: Sendable { case counting, ready, deleting, finished, cancelled }
        public var phase = Phase.counting
        public var itemsTotal = 0, itemsDone = 0
        /// Space on the disk, from the allocated blocks.
        public var bytesTotal: Int64 = 0, bytesDone: Int64 = 0
        public var failures: [String] = []
        public var failureCount = 0
        public init() {}
        public var isActive: Bool { phase == .counting || phase == .deleting }
        public var fraction: Double { itemsTotal > 0 ? min(1, Double(itemsDone) / Double(itemsTotal)) : 0 }
    }

    /// More threads help little on external disks, whose drivers mostly work one request at a time.
    public static let threads = 8
    /// The list keeps this many failures. The count covers all of them.
    static let failureLimit = 500

    public let paths: [String]
    private let state = Locked(Status())
    private let cancelFlag = Locked(false)
    private var files: [Entry] = [], folders: [Entry] = []

    private struct Entry: Sendable {
        let path: String
        let size: Int64
        let level: Int
        let identity: Identity
    }

    /// A selection refers to the item itself, even when the last component is a symbolic link.
    public struct Identity: Sendable, Equatable {
        private let device: dev_t
        private let inode: ino_t
        private let seconds: Int
        private let nanos: Int

        fileprivate init(_ st: stat) {
            device = st.st_dev; inode = st.st_ino
            seconds = st.st_birthtimespec.tv_sec; nanos = st.st_birthtimespec.tv_nsec
        }

        public init(path: String) throws {
            var st = stat()
            guard lstat(path, &st) == 0 else { throw POSIXFailure("The item could not be read") }
            self.init(st)
        }

        public func check(_ path: String) throws {
            guard try Identity(path: path) == self else { throw POSIXFailure("The item could not be deleted", code: ESTALE) }
        }
    }
    private struct Cancelled: Error {}

    public init(paths: [String]) { self.paths = paths }

    public var status: Status { state.current }
    public func cancel() { cancelFlag.withLock { $0 = true } }

    /// Lists the items. Blocks, so call it on a background thread.
    public func prepare() {
        for root in paths {
            if cancelFlag.current { break }
            if Self.refusal(root) != nil { fail(root, POSIXFailure("The item could not be deleted", code: EPERM)); continue }
            list(root)
        }
        state.withLock {
            $0.phase = cancelFlag.current ? .cancelled : .ready
            $0.itemsTotal = files.count + folders.count
            $0.bytesTotal = (files + folders).reduce(0) { $0 + $1.size }
        }
    }

    /// Deletes what `prepare` listed. Blocks, so call it on a background thread.
    @discardableResult
    public func run() -> Status {
        let started = state.withLock { status in
            guard status.phase == .ready else { return false }
            status.phase = .deleting
            return true
        }
        guard started else { return state.current }
        defer { files = []; folders = [] }
        do {
            guard let access = try? PathAccess.acquire(paths, deleting: true) else {
                for path in paths { fail(path, POSIXFailure("The item could not be deleted", code: EBUSY)) }
                state.withLock { $0.phase = .finished }
                return state.current
            }
            defer { access.release() }
            let list = files
            try runParallel(list.count, threads: Self.threads, context: {}) { [self] i, _ in
                if cancelFlag.current { throw Cancelled() }
                remove(list[i], folder: false)
            }
            // A folder can only go once its content is gone, so one level at a time.
            for level in Set(folders.map(\.level)).sorted(by: >) {
                let batch = folders.filter { $0.level == level }
                try runParallel(batch.count, threads: Self.threads, context: {}) { [self] i, _ in
                    if cancelFlag.current { throw Cancelled() }
                    remove(batch[i], folder: true)
                }
            }
            state.withLock { $0.phase = .finished }
        } catch {
            state.withLock { $0.phase = .cancelled }
        }
        return state.current
    }

    private func list(_ root: String) {
        var rootStat = stat()
        guard lstat(root, &rootStat) == 0 else {
            if errno != ENOENT { fail(root, POSIXFailure("The item could not be read")) }
            return
        }
        let parent = (root as NSString).deletingLastPathComponent
        guard let resolved = realpath(parent, nil) else { fail(root, POSIXFailure("The item could not be read")); return }
        defer { free(resolved) }
        let canonical = String(cString: resolved) + "/" + (root as NSString).lastPathComponent
        guard Self.refusal(canonical) == nil, (try? Identity(path: canonical)) == Identity(rootStat) else {
            fail(root, POSIXFailure("The item could not be deleted", code: ESTALE)); return
        }
        let start = strdup(canonical)
        defer { free(start) }
        guard let fts = fts_open([start, nil], FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
            fail(root, POSIXFailure("The item could not be read"))
            return
        }
        defer { fts_close(fts) }
        while let e = fts_read(fts) {
            if cancelFlag.current { return }
            let p = e.pointee, path = String(cString: p.fts_path)
            func record() -> Entry? {
                guard let st = p.fts_statp?.pointee else { fail(path, POSIXFailure("The item could not be read", code: EIO)); return nil }
                return Entry(
                    path: path, size: Int64(st.st_blocks) * 512, level: Int(p.fts_level),
                    identity: Identity(st))
            }
            switch Int32(p.fts_info) {
            case FTS_D:
                // Another volume is mounted here. Its folder stays, and so do the folders above it.
                if let s = p.fts_statp, s.pointee.st_dev != rootStat.st_dev {
                    fts_set(fts, e, FTS_SKIP)
                    fail(path, POSIXFailure("Another volume is mounted here", code: EBUSY))
                }
            case FTS_DP:
                if let s = p.fts_statp, s.pointee.st_dev != rootStat.st_dev { continue }
                if let entry = record() { folders.append(entry) }
            case FTS_DNR, FTS_ERR, FTS_NS:
                fail(path, POSIXFailure("The item could not be read", code: p.fts_errno))
            case FTS_DC:
                continue
            default:
                if let entry = record() { files.append(entry) }
            }
        }
    }

    private func remove(_ e: Entry, folder: Bool) {
        let path = e.path as NSString
        let fd = open(path.deletingLastPathComponent, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY)
        defer { if fd >= 0 { close(fd) } }
        var st = stat()
        let name = path.lastPathComponent
        var r: Int32 = -1
        if fd >= 0, fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 {
            guard Identity(st) == e.identity else {
                fail(e.path, POSIXFailure("The item could not be deleted", code: ESTALE)); return
            }
            r = unlinkat(fd, name, folder ? AT_REMOVEDIR : 0)
        }
        let code = errno
        // Already gone counts as done. macOS removes the ._ file of an item on exFAT together with the item.
        if r == 0 || code == ENOENT {
            state.withLock {
                $0.itemsDone += 1; $0.bytesDone += e.size
            }
            return
        }
        // A folder keeps an item that could not be deleted, which is reported already.
        if folder, code == ENOTEMPTY, hasFailure(inside: e.path) { return }
        fail(e.path, POSIXFailure("The item could not be deleted", code: code))
    }

    private func fail(_ path: String, _ error: POSIXFailure) {
        state.withLock {
            $0.failureCount += 1
            if $0.failures.count < Self.failureLimit { $0.failures.append(Fmt.labeled(path, error.localizedDescription)) }
        }
        failed.withLock { $0.append(path) }
    }
    private let failed = Locked<[String]>([])
    private func hasFailure(inside folder: String) -> Bool { failed.current.contains { $0.hasPrefix(folder + "/") } }

    // MARK: Checks

    /// Why a path must not be deleted, or nil. Whole volumes, the folders of macOS, and the home folder with its standard
    /// folders are refused.
    public static func refusal(_ path: String, home: String = NSHomeDirectory(), isMountPoint: (String) -> Bool = isMountPoint) -> String? {
        let p = (path as NSString).standardizingPath
        guard p.hasPrefix("/"), p != "/" else { return localized("A whole volume cannot be deleted.") }
        let parent = (p as NSString).deletingLastPathComponent
        let actual = ((parent as NSString).resolvingSymlinksInPath as NSString).appendingPathComponent((p as NSString).lastPathComponent)
        if isMountPoint(p) || (actual != p && isMountPoint(actual)) { return localized("A whole volume cannot be deleted.") }
        let top = actual.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        if p.split(separator: "/").count == 1 || actual.split(separator: "/").count == 1
            || ["system", "usr", "bin", "sbin"].contains(top.lowercased())
        {
            return localized("macOS needs this folder.")
        }
        let h = (home as NSString).standardizingPath
        var st = stat()
        let directory = lstat(p, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
        if h == p || h.hasPrefix(p + "/") || (directory && FileIdentity.contains(p, h)) {
            return localized("This is your home folder or one above it.")
        }
        let standard = ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public", "Applications"]
        let id = directory ? FileIdentity(p) : nil
        if standard.contains(where: { p == h + "/" + $0 || (id != nil && id == FileIdentity(h + "/" + $0)) }) {
            return localized("macOS needs this folder.")
        }
        return nil
    }

    /// Whether a path and one of the others are the same or one contains the other.
    public static func overlaps(_ path: String, _ others: [String]) -> Bool {
        PathAccess.overlaps(path, others)
    }

    public static func isMountPoint(_ path: String) -> Bool {
        var s = statfs()
        guard statfs(path, &s) == 0 else { return false }
        let mount = withUnsafePointer(to: &s.f_mntonname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return mount == (path as NSString).standardizingPath || (FileIdentity(mount).map { $0 == FileIdentity(path) } ?? false)
    }
}
