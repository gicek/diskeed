import CoreServices
import Foundation

public struct SpaceItem: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let isDirectory: Bool
    public let allocated: Int64
    public let logical: Int64
    public let files: Int
    public let denied: Bool
}

public struct SpaceProgress: Sendable, Hashable {
    public var files = 0
    public var directories = 0
    public var allocated: Int64 = 0
    public var denied = 0
    public var current = ""
    public var seconds = 0.0
    public init(files: Int = 0, directories: Int = 0, allocated: Int64 = 0, denied: Int = 0, current: String = "", seconds: Double = 0) {
        self.files = files; self.directories = directories; self.allocated = allocated
        self.denied = denied; self.current = current; self.seconds = seconds
    }
}

/// An index of folder sizes. Only folders and large files have their own entry. Small files count towards their folder.
/// Public methods are thread-safe. A scanner is used for one `scan` or `load` and cannot continue after `cancel`.
public final class SpaceScanner: @unchecked Sendable {
    public static let bigFileLimit: Int64 = 20 << 20

    struct Node {
        var name: String
        var ownAlloc: Int64 = 0, ownLogical: Int64 = 0
        var alloc: Int64 = 0, logical: Int64 = 0
        var parent: Int32
        /// The children form a linked list, since an array per folder takes up much more memory. -1 ends it.
        var firstChild: Int32 = -1, next: Int32 = -1
        var ownFiles: Int32 = 0, files: Int32 = 0
        var denied = false, dead = false
    }
    struct BigFile { var name: String; var allocated: Int64; var logical: Int64 }

    public let root: String
    let cacheURL: URL
    private let device: Int32
    private let lock = NSLock()
    private let walk = DirectoryWalk<(Int32, String)>()
    private var nodes = ChunkedArray<Node>()
    private var big: [Int32: [BigFile]] = [:]
    /// Inode of a hard link and the directory that counts it.
    private var links: [UInt64: Int32] = [:]
    /// The inodes that a directory counts, to give them up when they leave it.
    private var owned: [Int32: [UInt64]] = [:]
    /// The directories that have a hard link but do not count it. One of them takes over when the counting one loses its link.
    private var waiting: [UInt64: [Int32]] = [:]
    /// Directories that have to be read again, because a hard link they hold is no longer counted elsewhere.
    private var reclaims: [Int32] = []
    private var current = ""
    private var directoryCount = 0, deniedCount = 0
    /// The index covers the whole folder. Only then it can be saved.
    private var isComplete = false
    private var started = 0.0, finishedIn = 0.0

    private let stream = Locked<EventStream?>(nil)
    private let eventQueue = DispatchQueue(label: "diskeed.fsevents", qos: .utility)
    // These three are only used on `eventQueue`.
    private var held: [EventStream.Event] = []
    private var ready = false
    /// The events up to this one are in the index.
    private var lastEvent: UInt64 = 0
    /// Earlier events are still arriving after `load`. Until they are in the index, it must not be saved.
    private var catchingUp = false
    private let changeHandler = Locked<(@Sendable () -> Void)?>(nil)
    /// Called on a background thread after the content changed.
    public var onChange: (@Sendable () -> Void)? {
        get { changeHandler.current }
        set { changeHandler.withLock { $0 = newValue } }
    }
    private let saving = NSLock()

    /// caches: the folder for saved scans, by default in the data folder of the app.
    public init?(root: String, caches: URL = AppFiles.directory.appendingPathComponent("scans", isDirectory: true)) {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(root, &buf) != nil, let e = DirEntry.stat(String(cBuffer: buf)), e.kind == .directory else { return nil }
        self.root = String(cBuffer: buf)
        device = e.device
        cacheURL = Self.cacheURL(self.root, in: caches)
    }

    /// The entries of a directory of this volume. Nil if it cannot be read.
    ///
    /// Another volume mounted at the path counts as empty. Its entry in the parent folder looks like a folder of this volume.
    private func list(_ path: String, _ reader: BulkReader) -> [DirEntry]? {
        guard let list = try? reader.list(path) else { return nil }
        return reader.device == device ? list : []
    }

    public func cancel() { walk.cancel() }

    public var progress: SpaceProgress {
        lock.lock(); defer { lock.unlock() }
        guard let r = nodes.first else { return SpaceProgress() }
        return SpaceProgress(
            files: Int(r.files), directories: directoryCount, allocated: r.alloc, denied: deniedCount,
            current: DataVolume.display(current), seconds: finishedIn > 0 ? finishedIn : started > 0 ? now() - started : 0)
    }

    // MARK: Scanning

    /// A complete scan. Blocks, and returns whether it ran to the end.
    public func scan(threads: Int = 8) -> Bool {
        startWatching(since: UInt64(kFSEventStreamEventIdSinceNow))
        lock.lock()
        nodes = ChunkedArray(); nodes.append(Node(name: root, parent: -1)); big = [:]; links = [:]; owned = [:]; waiting = [:]
        reclaims = []
        directoryCount = 0; deniedCount = 0; started = now(); finishedIn = 0
        lock.unlock()
        let ok = walk.run([(0, root)], threads: threads) { [self] job, reader in
            lock.withLock { current = job.1 }
            let list = list(job.1, reader)
            return lock.withLock { apply(list, job.0, job.1) }
        }
        lock.lock()
        finishedIn = now() - started; isComplete = ok
        lock.unlock()
        if ok { releaseHeldEvents() } else { stopWatching() }
        return ok
    }

    /// Updates the totals of one directory and returns new subdirectories to scan. The caller holds the lock.
    private func apply(_ list: [DirEntry]?, _ id: Int32, _ path: String) -> [(Int32, String)] {
        let i = Int(id)
        guard !nodes[i].dead else { return [] }
        guard let list else {
            // Keep the existing numbers of an unreadable directory and only mark it.
            if !nodes[i].denied { nodes[i].denied = true; deniedCount += 1 }
            return []
        }
        if nodes[i].denied { nodes[i].denied = false; deniedCount -= 1 }
        var alloc: Int64 = 0, logical: Int64 = 0, files = 0
        var bigs: [BigFile] = [], subdirs: [String] = []
        for e in list {
            if e.kind == .directory {
                if e.device == device { subdirs.append(e.name) }  // Leave out other volumes mounted here.
                continue
            }
            files += 1
            if e.links > 1 {
                if let owner = links[e.fileID], owner != id, !nodes[Int(owner)].dead {
                    if waiting[e.fileID]?.contains(id) != true { waiting[e.fileID, default: []].append(id) }
                    continue
                }
                // Several hard links in one directory count once as well.
                if seen.contains(e.fileID) { continue }
                seen.insert(e.fileID); links[e.fileID] = id
                if let others = waiting[e.fileID]?.filter({ $0 != id }) { waiting[e.fileID] = others.isEmpty ? nil : others }
            }
            alloc += e.allocated; logical += e.logical
            if e.allocated >= Self.bigFileLimit { bigs.append(BigFile(name: e.name, allocated: e.allocated, logical: e.logical)) }
        }
        for inode in owned[id] ?? [] where !seen.contains(inode) { giveUp(inode, id) }
        owned[id] = seen.isEmpty ? nil : Array(seen)
        seen.removeAll(keepingCapacity: true)
        big[id] = bigs.isEmpty ? nil : bigs

        let da = alloc - nodes[i].ownAlloc, dl = logical - nodes[i].ownLogical, df = files - Int(nodes[i].ownFiles)
        nodes[i].ownAlloc = alloc; nodes[i].ownLogical = logical; nodes[i].ownFiles = Int32(clamping: files)
        propagate(id, da, dl, df)

        var existing: [String: Int32] = [:]
        for c in children(id) { existing[nodes[Int(c)].name] = c }
        var fresh: [(Int32, String)] = []
        let base = path == "/" ? "" : path
        for n in subdirs where existing.removeValue(forKey: n) == nil {
            let c = Int32(nodes.count)
            nodes.append(Node(name: n, parent: id, next: nodes[i].firstChild))
            nodes[i].firstChild = c
            directoryCount += 1
            fresh.append((c, base + "/" + n))
        }
        if !existing.isEmpty {
            // Taken out of the list in one pass. One search per folder would take long for a folder that loses thousands.
            let gone = Set(existing.values)
            var kept: Int32 = -1
            for c in children(id).reversed() where !gone.contains(c) { nodes[Int(c)].next = kept; kept = c }
            nodes[i].firstChild = kept
            for c in gone { remove(c, unlinked: true) }
        }
        return fresh
    }
    private var seen = Set<UInt64>()

    /// A directory no longer has the hard link that it counted. The directories that wait for it are read again: the first
    /// that still has it takes over, and the others wait again. A waiting one may have lost its link meanwhile.
    private func giveUp(_ inode: UInt64, _ id: Int32) {
        guard links[inode] == id else { return }
        links[inode] = nil
        for other in waiting.removeValue(forKey: inode) ?? [] where other != id && !nodes[Int(other)].dead { reclaims.append(other) }
    }

    private func children(_ id: Int32) -> [Int32] { Self.children(id, in: nodes) }

    private static func children(_ id: Int32, in nodes: ChunkedArray<Node>) -> [Int32] {
        var out: [Int32] = [], c = nodes[Int(id)].firstChild
        while c >= 0 { out.append(c); c = nodes[Int(c)].next }
        return out
    }

    private func propagate(_ id: Int32, _ a: Int64, _ l: Int64, _ f: Int) {
        guard a != 0 || l != 0 || f != 0 else { return }
        var p = id
        while p >= 0 {
            nodes[Int(p)].alloc += a; nodes[Int(p)].logical += l; nodes[Int(p)].files += Int32(clamping: f)
            p = nodes[Int(p)].parent
        }
    }

    /// - Parameter unlinked: The caller has taken the directory out of the list of its parent already.
    private func remove(_ id: Int32, unlinked: Bool = false) {
        let n = nodes[Int(id)]
        propagate(n.parent, -n.alloc, -n.logical, -Int(n.files))
        if unlinked {
        } else if nodes[Int(n.parent)].firstChild == id {
            nodes[Int(n.parent)].firstChild = n.next
        } else if let before = children(n.parent).first(where: { nodes[Int($0)].next == id }) {
            nodes[Int(before)].next = n.next
        }
        var pending = [id]
        while let x = pending.popLast() {
            pending.append(contentsOf: children(x))
            if nodes[Int(x)].denied { deniedCount -= 1 }
            nodes[Int(x)] = Node(name: "", parent: -1, dead: true)
            big[x] = nil
            for inode in owned.removeValue(forKey: x) ?? [] { giveUp(inode, x) }
            directoryCount -= 1
        }
    }

    // MARK: Queries

    private func find(_ path: String) -> Int32? {
        guard !nodes.isEmpty else { return nil }
        if path == root { return 0 }
        let base = root == "/" ? "/" : root + "/"
        guard path.hasPrefix(base) else { return nil }
        var id: Int32 = 0
        for part in path.dropFirst(base.count).split(separator: "/") {
            guard let c = children(id).first(where: { nodes[Int($0)].name == part }) else { return nil }
            id = c
        }
        return id
    }

    private func path(_ id: Int32) -> String {
        var parts: [String] = [], p = id
        while p > 0 { parts.append(nodes[Int(p)].name); p = nodes[Int(p)].parent }
        return ((root == "/" ? [""] : [root]) + parts.reversed()).joined(separator: "/")
    }

    private func item(_ c: Int32, _ path: String) -> SpaceItem {
        let n = nodes[Int(c)]
        return SpaceItem(
            path: path, name: n.name, isDirectory: true, allocated: n.alloc, logical: n.logical,
            files: Int(n.files), denied: n.denied)
    }

    public func summary(_ path: String) -> SpaceItem? {
        lock.lock(); defer { lock.unlock() }
        return find(path).map { item($0, path) }
    }

    /// Subdirectories, largest first.
    public func subdirectories(_ path: String) -> [SpaceItem] {
        lock.lock(); defer { lock.unlock() }
        guard let id = find(path) else { return [] }
        return children(id).map { item($0, path + "/" + nodes[Int($0)].name) }
            .sorted { $0.allocated > $1.allocated }
    }

    /// Everything in a folder: subdirectories from the index, files read from the disk.
    public func contents(_ path: String) -> [SpaceItem] {
        let files = ((try? BulkReader().list(path)) ?? []).filter { $0.kind != .directory }.map {
            SpaceItem(
                path: path + "/" + $0.name, name: $0.name, isDirectory: false, allocated: $0.allocated,
                logical: $0.logical, files: 1, denied: false)
        }
        return (subdirectories(path) + files).sorted { $0.allocated > $1.allocated }
    }

    public func largestFiles(limit: Int = 200, under path: String? = nil) -> [SpaceItem] {
        lock.lock(); defer { lock.unlock() }
        let prefix = path.map { $0 == root ? "" : $0 + "/" } ?? ""
        var all = big.flatMap { id, fs in fs.map { (id, $0) } }
        all.sort { $0.1.allocated > $1.1.allocated }
        var out: [SpaceItem] = []
        for (id, f) in all {
            let p = self.path(id) + "/" + f.name
            guard prefix.isEmpty || p.hasPrefix(prefix) else { continue }
            out.append(
                SpaceItem(path: p, name: f.name, isDirectory: false, allocated: f.allocated, logical: f.logical, files: 1, denied: false))
            if out.count == limit { break }
        }
        return out
    }

    // MARK: Live updates

    private func startWatching(since: UInt64) {
        stopWatching()
        let fromNow = since == UInt64(kFSEventStreamEventIdSinceNow)
        eventQueue.sync {
            held = []; ready = false; catchingUp = !fromNow
            lastEvent = fromNow ? FSEventsGetCurrentEventId() : since
        }
        let new = EventStream(
            [DataVolume.display(root)], since: since, latency: 1, flags: kFSEventStreamCreateFlagWatchRoot, queue: eventQueue
        ) { [weak self] in self?.received($0) }
        stream.withLock { $0 = new }
    }

    /// Ends live updates. The index stays as it is.
    public func stopWatching() {
        // Releases the stream outside the lock.
        _ = stream.withLock { s in
            defer { s = nil }
            return s
        }
    }

    private func received(_ events: [EventStream.Event]) {
        if ready { handle(events) } else { held.append(contentsOf: events) }
    }

    private func releaseHeldEvents() {
        eventQueue.async { [self] in
            ready = true; let h = held; held = []; handle(h)
        }
    }

    /// Reads folders again, as an event for each of them does, and returns when the index has them. During a scan, they are
    /// read after it. For changes that macOS does not report, such as the removal of `.fseventsd`. Blocks.
    ///
    /// macOS can report the change of a file with several hard links under the folder of another link. The folder that
    /// changed is then read again only with its next own event.
    public func reread(_ folders: [String]) {
        eventQueue.sync { received(folders.map { EventStream.Event(path: $0, flags: 0, id: 0) }) }
    }

    private func handle(_ events: [EventStream.Event]) {
        defer {
            // Only now are these events in the index.
            lastEvent = max(lastEvent, events.last?.id ?? 0)
            if events.contains(where: { $0.has(kFSEventStreamEventFlagHistoryDone) }) { catchingUp = false }
        }
        var paths: [String: Bool] = [:]
        for e in events where !e.has(kFSEventStreamEventFlagHistoryDone) {
            var p = e.path.count > 1 && e.path.hasSuffix("/") ? String(e.path.dropLast()) : e.path
            if root.hasPrefix(DataVolume.path), !p.hasPrefix(DataVolume.path) { p = p == "/" ? DataVolume.path : DataVolume.path + p }
            paths[p] = (paths[p] ?? false) || e.has(kFSEventStreamEventFlagMustScanSubDirs)
        }
        guard !paths.isEmpty else { return }
        disableMaterializationOnThisThread()
        let reader = BulkReader()
        // Parents first, since a new subtree is scanned as a whole.
        for (p, deep) in paths.sorted(by: { $0.key.count < $1.key.count }) { refresh(p, deep: deep, reader) }
        changeHandler.current?()
    }

    private func refresh(_ path: String, deep: Bool, _ reader: BulkReader) {
        var target = path
        lock.lock()
        // Go up to the closest known parent while the directory is not in the index.
        while find(target) == nil, target.count > root.count { target = (target as NSString).deletingLastPathComponent }
        var pending: [(Int32, String)] = find(target).map { [($0, target)] } ?? []
        lock.unlock()
        while let (id, p) = pending.popLast() {
            if walk.isCancelled {
                // The index misses this change but `lastEvent` is past it, so it must not be saved.
                lock.withLock { isComplete = false }
                return
            }
            var st = stat()
            if lstat(p, &st) != 0, errno == ENOENT {
                lock.lock()
                if id > 0, !nodes[Int(id)].dead { remove(id) }
                pending.append(contentsOf: reclaims.filter { !nodes[Int($0)].dead }.map { ($0, self.path($0)) })
                reclaims = []
                lock.unlock()
                continue
            }
            let list = list(p, reader)
            lock.lock()
            let alive = !nodes[Int(id)].dead
            let more = alive ? apply(list, id, p) : []
            if deep, alive {
                let known = Set(more.map(\.0))
                pending.append(
                    contentsOf: children(id).filter { !known.contains($0) }
                        .map { ($0, p + "/" + nodes[Int($0)].name) })
            }
            pending.append(contentsOf: reclaims.filter { !nodes[Int($0)].dead }.map { ($0, self.path($0)) })
            reclaims = []
            lock.unlock()
            pending.append(contentsOf: more)
        }
    }

    // MARK: Saved scans

    /// "DISKEED2". Another value marks a file of another format, which is ignored.
    private static let magic: UInt64 = 0x4449_534B_4545_4432

    private static func cacheURL(_ root: String, in dir: URL) -> URL {
        var h: UInt64 = 0xcbf29ce484222325
        for b in root.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return dir.appendingPathComponent(String(h, radix: 16) + ".scan")
    }

    private func eventsUUID() -> String? {
        FSEventsCopyUUIDForDevice(device).flatMap { CFUUIDCreateString(nil, $0) as String? }
    }

    /// Saves the index together with the last event ID, so that `load` can catch up from there. Returns whether it was saved.
    @discardableResult
    public func save() -> Bool {
        // One at a time, since all of them write the same file.
        saving.lock(); defer { saving.unlock() }
        guard let uuid = eventsUUID() else { return false }
        // Waits for the events that are being handled, so the index and the event ID belong together.
        let event = eventQueue.sync { ready && !catchingUp ? lastEvent : 0 }
        guard event > 0 else { return false }
        // Queries go on while the copy is written. Only what changes meanwhile is copied in memory.
        lock.lock()
        let complete = isComplete, nodes = nodes, big = big, links = links, waiting = waiting, took = finishedIn
        lock.unlock()
        guard complete else { return false }

        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Written in parts, because the data of a whole disk would need a large buffer.
        let part = cacheURL.appendingPathExtension("part")
        guard FileManager.default.createFile(atPath: part.path, contents: nil), let file = try? FileHandle(forWritingTo: part) else {
            return false
        }
        defer { try? FileManager.default.removeItem(at: part) }
        var d = Data(), written = true
        func flush() {
            do { try file.write(contentsOf: d) } catch { written = false }
            d.removeAll(keepingCapacity: true)
        }
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        func put(_ s: String) { let u = Array(s.utf8); put(UInt32(u.count)); d.append(contentsOf: u) }
        put(Self.magic); put(root); put(uuid); put(event); put(took)
        // Number the nodes in preorder and leave out deleted ones.
        var order: [Int32] = [], map = [Int32](repeating: -1, count: nodes.count), pending: [Int32] = [0]
        while let x = pending.popLast() {
            map[Int(x)] = Int32(order.count); order.append(x)
            pending.append(contentsOf: Self.children(x, in: nodes))
        }
        put(UInt32(order.count))
        for x in order {
            let n = nodes[Int(x)]
            put(n.name); put(n.parent < 0 ? -1 : map[Int(n.parent)]); put(n.ownAlloc); put(n.ownLogical); put(n.ownFiles); put(n.denied)
            let b = big[x] ?? []
            put(UInt32(b.count))
            for f in b { put(f.name); put(f.allocated); put(f.logical) }
            if d.count > 1 << 18 { flush() }
        }
        // Pairs of an inode and a directory. An inode has one directory that counts it, and can have several that wait.
        for table in [links.map { ($0.key, $0.value) }, waiting.flatMap { inode, ids in ids.map { (inode, $0) } }] {
            let live = table.filter { map[Int($0.1)] >= 0 }
            put(UInt32(live.count))
            for (k, v) in live {
                put(k); put(map[Int(v)])
                if d.count > 1 << 18 { flush() }
            }
        }
        flush()
        guard written, (try? file.close()) != nil else { return false }
        return rename(part.path, cacheURL.path) == 0
    }

    /// Loads the saved index and catches up with later changes.
    public func load() -> Bool {
        guard let uuid = eventsUUID(), let d = try? Data(contentsOf: cacheURL, options: .mappedIfSafe) else { return false }
        var event: UInt64 = 0
        let ok: Bool = d.withUnsafeBytes { raw in
            var off = 0, bad = false
            func get<T>(_ t: T.Type, _ zero: T) -> T {
                guard !bad, off + MemoryLayout<T>.size <= raw.count else { bad = true; return zero }
                defer { off += MemoryLayout<T>.size }
                return raw.loadUnaligned(fromByteOffset: off, as: T.self)
            }
            func str() -> String {
                let n = Int(get(UInt32.self, 0))
                guard !bad, off + n <= raw.count else { bad = true; return "" }
                defer { off += n }
                return String(decoding: raw[off..<off + n], as: UTF8.self)
            }
            guard get(UInt64.self, 0) == Self.magic, str() == root, str() == uuid else { return false }
            event = get(UInt64.self, 0)
            // Not the value that stands for the present: the changes since the scan would never arrive.
            guard event > 0, event != UInt64(kFSEventStreamEventIdSinceNow) else { return false }
            let took = get(Double.self, 0)
            let count = Int(get(UInt32.self, 0))
            var ns = ChunkedArray<Node>(), bg: [Int32: [BigFile]] = [:]
            for i in 0..<count {
                if bad { return false }
                var n = Node(name: str(), parent: get(Int32.self, -1))
                n.ownAlloc = get(Int64.self, 0); n.ownLogical = get(Int64.self, 0); n.ownFiles = get(Int32.self, 0)
                n.denied = get(UInt8.self, 0) != 0
                n.alloc = n.ownAlloc; n.logical = n.ownLogical; n.files = n.ownFiles
                guard n.parent < Int32(i), (n.parent >= 0) == (i > 0), n.ownAlloc >= 0, n.ownLogical >= 0, n.ownFiles >= 0 else {
                    return false
                }
                if n.parent >= 0 { n.next = ns[Int(n.parent)].firstChild; ns[Int(n.parent)].firstChild = Int32(i) }
                ns.append(n)
                let b = Int(get(UInt32.self, 0))
                for _ in 0..<b {
                    if bad { return false }
                    bg[Int32(i), default: []].append(BigFile(name: str(), allocated: get(Int64.self, 0), logical: get(Int64.self, 0)))
                }
            }
            // The directories that count hard links, and those that wait for one.
            var counting: [UInt64: Int32] = [:], others: [UInt64: [Int32]] = [:]
            for t in 0..<2 {
                for _ in 0..<Int(get(UInt32.self, 0)) {
                    if bad { return false }
                    let k = get(UInt64.self, 0), v = get(Int32.self, 0)
                    guard v >= 0, Int(v) < ns.count else { return false }
                    if t == 0 { counting[k] = v } else { others[k, default: []].append(v) }
                }
            }
            guard !bad, !ns.isEmpty, off == raw.count else { return false }
            var own: [Int32: [UInt64]] = [:]
            for (inode, id) in counting { own[id, default: []].append(inode) }
            var unreadable = ns[0].denied ? 1 : 0
            for i in stride(from: ns.count - 1, to: 0, by: -1) {
                if ns[i].denied { unreadable += 1 }
                let p = Int(ns[i].parent)
                // Sizes that do not add up come from a damaged file.
                let (a, tooMuch) = ns[p].alloc.addingReportingOverflow(ns[i].alloc)
                let (l, tooLong) = ns[p].logical.addingReportingOverflow(ns[i].logical)
                let (f, tooMany) = ns[p].files.addingReportingOverflow(ns[i].files)
                guard !tooMuch, !tooLong, !tooMany else { return false }
                ns[p].alloc = a; ns[p].logical = l; ns[p].files = f
            }
            lock.lock()
            nodes = ns; big = bg; links = counting; waiting = others; owned = own; reclaims = []
            finishedIn = max(took, 0.001); isComplete = true
            directoryCount = ns.count - 1; deniedCount = unreadable
            lock.unlock()
            return true
        }
        guard ok else { return false }
        startWatching(since: event)
        guard !walk.isCancelled else { stopWatching(); return false }
        releaseHeldEvents()
        return true
    }
}
