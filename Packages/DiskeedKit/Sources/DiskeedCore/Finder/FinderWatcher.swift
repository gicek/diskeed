import CoreServices
import Foundation

/// Watches the copies that Finder makes.
///
/// Finder publishes the progress of each item with `Progress.publish()`, but only to subscribers of that item or its
/// parent folder. File system events therefore tell where files appear, and the watcher subscribes to those folders.
/// Subscribing during a copy works too. Everything runs on the main thread, except the event handling on `queue` and the
/// reads of disks and processes on `hardware`.
public final class FinderWatcher: @unchecked Sendable {
    /// Finder counts an extra 32 KB for each item, including folders.
    static let itemWeight: Int64 = 32768
    static func dataBytes(_ weighted: Int64, items: Int) -> Int64 { max(0, weighted - Int64(max(0, items)) * itemWeight) }

    public private(set) var copies: [FinderCopy] = []
    /// Called on the main thread after each change.
    public var onChange: (() -> Void)?
    /// Called on the main thread when a copy ends.
    public var onFinish: ((FinderCopy) -> Void)?

    private struct Item {
        let job: UUID, path: String
        var progress: Progress?
        var bytesTotal: Int64 = 0, bytesDone: Int64 = 0, itemsTotal = 0, itemsDone = 0
        var ended = false, finished = false, touched = 0.0
    }
    private var items: [String: Item] = [:]
    private var subscriptions: [String: (token: Any, used: Double)] = [:]
    private var pinned = Set<String>()
    private var endedAt: [UUID: Double] = [:]
    private var measured: [UUID: (time: Double, bytes: Int64, items: Int)] = [:]
    private var startTimes: [UUID: Double] = [:]
    private var sampleGap: [UUID: Double] = [:]
    private var timer: Timer?

    /// Disks and processes are read here, since that can take long.
    private let hardware = DispatchQueue(label: "diskeed.finder.hardware", qos: .utility)
    /// Only used on `hardware`.
    private let sampler = ActivitySampler()
    private var sampledAt = 0.0
    private struct Readings {
        /// Bytes read per disk since the main thread took them last.
        var read: [String: Double] = [:]
        /// The source files that were found, by copy.
        var sources: [UUID: String] = [:]
        var isSearching = false
    }
    private let readings = Locked(Readings())

    private let queue = DispatchQueue(label: "diskeed.finder", qos: .utility)
    private var stream: EventStream?
    private var roots: [String] = []
    /// The items of the last seconds, which tell what a copy wrote before it was noticed. Only used on `queue`.
    private var recent: [(time: Double, path: String, isDirectory: Bool)] = []
    private static let recentSeconds = 5.0, recentLimit = 8000
    /// Only used on `queue`.
    private var interest = FolderInterest()
    private var tracked: [String: CopiedFiles] = [:]
    private let sizes = Locked<[String: CopiedFiles.Snapshot]>([:])

    public init() {}

    // MARK: Scope

    /// Watches the home folder and all writable external and network volumes. Call it again when the volumes change.
    public func watch(_ volumes: [VolumeInfo]) {
        let home = NSHomeDirectory()
        let new = [home, "/Users/Shared", "/Applications"] + volumes.filter { !$0.isStartup && !$0.readOnly }.map(\.path)
        guard new != roots else { return }
        stream = nil
        roots = new
        pinned = Set(new + ["Desktop", "Documents", "Downloads", "Movies", "Pictures", "Music"].map { home + "/" + $0 })
        for p in pinned { subscribe(p) }
        for p in subscriptions.keys where !roots.contains(where: { Self.contains($0, p) }) { unsubscribe(p) }
        startStream(home)
    }

    static func contains(_ folder: String, _ path: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    private func startStream(_ home: String) {
        // These folders are busy but never the destination of a Finder copy. macOS allows at most eight exclusions.
        let busy = ["Caches", "Containers", "Group Containers", "Application Support", "Logs", "Developer", "Metadata", "Biome"]
        stream = EventStream(
            roots, latency: 0.4, flags: kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer,
            excluding: busy.map { home + "/Library/" + $0 }, queue: queue
        ) { [weak self] in self?.received($0) }
    }

    // MARK: File system events (on `queue`)

    private func received(_ events: [EventStream.Event]) {
        let t = now()
        var folders = Set<String>(), last: Substring?
        for e in events {
            let created = e.has(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed)
            guard created || e.has(kFSEventStreamEventFlagItemModified),
                e.has(kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemIsSymlink)
            else { continue }
            let item = FolderInterest.split(e.path)
            guard !item.isSidecar else { continue }
            let isDirectory = e.has(kFSEventStreamEventFlagItemIsDir)
            recent.append((t, e.path, isDirectory))
            for (root, files) in tracked where Self.contains(root, e.path) { files.add(e.path, isDirectory: isDirectory) }
            // The events of one folder mostly follow each other, and the folder is needed once.
            if created, last.map({ !$0.utf8.elementsEqual(item.folder.utf8) }) ?? true {
                folders.insert(String(item.folder)); last = item.folder
            }
        }
        if !tracked.isEmpty { publishSizes() }
        // In the order of time, so what is too old is at the front.
        if let first = recent.first, first.time < t - Self.recentSeconds || recent.count > Self.recentLimit {
            let fresh = recent.firstIndex { $0.time >= t - Self.recentSeconds } ?? recent.count
            recent.removeFirst(max(fresh, recent.count - Self.recentLimit))
        }
        // With the folders above, to find the copied item when joining midway. Nothing is left to do for a folder that
        // was handed on a moment ago, which is the rule while something else than Finder writes files.
        let list = interest.take(folders, at: t)
        guard !list.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let roots = self.roots
            for p in list where roots.contains(where: { Self.contains($0, p) }) { self.subscribe(p) }
            self.trimSubscriptions()
        }
    }

    /// Copies the current sizes for the main thread, which must not wait for `queue`: a slow volume may block it.
    private func publishSizes() { sizes.withLock { $0 = tracked.mapValues(\.snapshot) } }

    // MARK: Subscriptions (main thread)

    private func subscribe(_ path: String) {
        if subscriptions[path] != nil { subscriptions[path]!.used = now(); return }
        let token = Progress.addSubscriber(forFileURL: URL(fileURLWithPath: path)) { [weak self] p in
            guard let key = self?.published(p) else { return nil }
            return { [weak self] in self?.ended(key, p) }
        }
        subscriptions[path] = (token, now())
    }
    private func unsubscribe(_ path: String) {
        guard let s = subscriptions.removeValue(forKey: path) else { return }
        Progress.removeSubscriber(s.token)
        queue.async { [self] in interest.forget(path) }
    }
    /// Keeps folders with a running copy, which would otherwise stop reporting.
    private func trimSubscriptions() {
        let t = now()
        let idle = subscriptions.filter { s in
            !pinned.contains(s.key) && !items.values.contains { !$0.ended && Self.contains(s.key, $0.path) }
        }
        .sorted { $0.value.used < $1.value.used }
        let excess = subscriptions.count - 64
        for (i, s) in idle.enumerated() where i < excess || s.value.used < t - 60 { unsubscribe(s.key) }
    }

    private static func info(_ p: Progress, _ k: String) -> Any? { p.userInfo[ProgressUserInfoKey(k)] }
    private static func number(_ p: Progress, _ k: String) -> Int64 { max(0, (info(p, k) as? NSNumber)?.int64Value ?? 0) }

    private func published(_ p: Progress) -> String? {
        // Only Finder sets an item count. This rules out browser downloads and other progress.
        guard Self.info(p, "FileSystemItemsTotal") != nil, let url = Self.info(p, "NSProgressFileURLKey") as? URL else { return nil }
        let kind =
            (Self.info(p, "NSProgressFileOperationKindKey") as? String)
            ?? (Self.info(p, "NSProgressFileOperationKindKey") as? Progress.FileOperationKind)?.rawValue
        guard kind == Progress.FileOperationKind.copying.rawValue || kind == Progress.FileOperationKind.duplicating.rawValue else {
            return nil
        }
        let path = url.path, dest = (path as NSString).deletingLastPathComponent
        // The same item is reported for itself and for its parent folder.
        if let old = items[path], !old.ended { return nil }
        let job: UUID
        if let i = copies.firstIndex(where: { $0.isActive && $0.destination == dest }) {
            job = copies[i].id; copies[i].names.append(url.lastPathComponent)
        } else {
            var c = FinderCopy(destination: dest)
            c.names = [url.lastPathComponent]; job = c.id
            copies.append(c); startTimes[job] = now(); sampleGap[job] = 0.5
        }
        items[path] = Item(job: job, path: path, progress: p)
        endedAt[job] = nil
        queue.async { [self] in
            let t = CopiedFiles(); tracked[path] = t
            for e in recent where Self.contains(path, e.path) { t.add(e.path, isDirectory: e.isDirectory) }
            publishSizes()
        }
        if timer == nil {
            hardware.async { [self] in
                _ = sampler.disks(); sampledAt = now()
            }
            let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(t, forMode: .common); timer = t
        }
        onChange?()
        return path
    }

    private func ended(_ path: String, _ p: Progress) {
        guard var i = items[path], i.progress === p else { return }
        read(&i)
        i.finished = (p.isFinished || p.fractionCompleted >= 0.9995) && !p.isCancelled
        if i.finished { i.bytesDone = i.bytesTotal; i.itemsDone = i.itemsTotal }
        i.ended = true; i.progress = nil
        items[path] = i
        if !items.values.contains(where: { $0.job == i.job && !$0.ended }) { endedAt[i.job] = now() }
    }

    private func read(_ i: inout Item) {
        guard let p = i.progress else { return }
        let before = (i.bytesDone, i.itemsDone)
        defer { if before != (i.bytesDone, i.itemsDone) { i.touched = now() } }
        i.itemsTotal = max(i.itemsTotal, Int(Self.number(p, "FileSystemItemsTotal")))
        i.itemsDone = max(i.itemsDone, Int(Self.number(p, "FileSystemItemsCompleted")))
        i.bytesTotal = max(i.bytesTotal, Self.dataBytes(Self.number(p, "NSProgressByteTotalCountKey"), items: i.itemsTotal))
        i.bytesDone = min(
            i.bytesTotal, max(i.bytesDone, Self.dataBytes(Self.number(p, "NSProgressByteCompletedCountKey"), items: i.itemsDone)))
    }

    // MARK: Regular updates (main thread)

    private func tick() {
        let t = now()
        let (diskBytes, sources) = readings.withLock { r in
            defer { r.read = [:] }
            return (r.read, r.sources)
        }
        hardware.async { [self] in
            let rates = sampler.disks(), seconds = now() - sampledAt
            sampledAt += seconds
            readings.withLock { r in for (disk, rate) in rates { r.read[disk, default: 0] += rate.read * seconds } }
        }
        for k in items.keys where items[k]?.ended == false { read(&items[k]!) }
        let active = Set(copies.filter(\.isActive).map(\.id))
        let files = sizes.current
        for n in copies.indices where active.contains(copies[n].id) {
            var c = copies[n]
            let mine = items.values.filter { $0.job == c.id }
            c.bytesTotal = mine.reduce(0) { $0 + $1.bytesTotal }; c.itemsTotal = mine.reduce(0) { $0 + $1.itemsTotal }
            c.bytesDone = mine.reduce(0) { $0 + $1.bytesDone }; c.itemsDone = mine.reduce(0) { $0 + $1.itemsDone }
            let end = endedAt[c.id]
            c.elapsed = (end ?? t) - (startTimes[c.id] ?? t)
            for (disk, bytes) in diskBytes { c.diskReads[disk, default: 0] += bytes }
            if c.sourceFile == nil { c.sourceFile = sources[c.id] }
            sample(&c, t)

            var h = SizeHistogram(), seen = 0, folders = 0
            for i in mine {
                guard let f = files[i.path] else { continue }
                h.merge(i.ended ? f.all : f.settled); seen += f.count; folders += f.folders
            }
            // The item that moved last, so that the display does not stay on one that is already done.
            if let i = mine.filter({ !$0.ended && $0.touched > 0 }).max(by: { $0.touched < $1.touched }) {
                let last = files[i.path]?.last ?? ""
                c.currentFile =
                    last.isEmpty || last == i.path ? (i.path as NSString).lastPathComponent : String(last.dropFirst(i.path.count + 1))
            }
            c.histogram = Self.complete(h, files: max(seen, c.itemsTotal - folders), bytes: c.bytesTotal)

            // Selected items end one after another. Wait a moment before the whole copy counts as finished.
            if let end, t - end > 1 {
                c.state = mine.allSatisfy(\.finished) ? .finished : .stopped
                c.rate = 0; c.itemsPerSecond = 0; c.currentFile = ""
                copies[n] = c
                let gone = mine.map(\.path)
                gone.forEach { items[$0] = nil }
                queue.async { [self] in
                    gone.forEach { tracked[$0] = nil }; publishSizes()
                }
                endedAt[c.id] = nil; measured[c.id] = nil; startTimes[c.id] = nil; sampleGap[c.id] = nil
                readings.withLock { $0.sources[c.id] = nil }
                onFinish?(c)
            } else {
                if Int(t * 2) % 4 == 0 { findSource(c) }
                copies[n] = c
            }
        }
        copies.removeAll { !$0.isActive }
        if copies.isEmpty { timer?.invalidate(); timer = nil; trimSubscriptions() }
        onChange?()
    }

    private func sample(_ c: inout FinderCopy, _ t: Double) {
        guard c.itemsTotal > 0, endedAt[c.id] == nil else { return }
        guard let last = measured[c.id] else {
            measured[c.id] = (t, c.bytesDone, c.itemsDone)
            // A copy seen from the start counts from zero. When joining midway, leave out what is done.
            if c.fraction > 0.1 { c.bytesBefore = c.bytesDone }
            return
        }
        let gap = sampleGap[c.id] ?? 0.5
        guard t - last.time >= gap * 0.9 else { return }
        let dt = t - last.time, r = Double(max(0, c.bytesDone - last.bytes)) / dt, f = Double(max(0, c.itemsDone - last.items)) / dt
        // Finder reports progress in jumps, so average the last samples.
        c.samples.append(TransferSample(time: c.elapsed, rate: r, filesPerSecond: f))
        let near = c.samples.suffix(4)
        c.rate = near.map(\.rate).reduce(0, +) / Double(near.count)
        c.itemsPerSecond = near.map(\.filesPerSecond).reduce(0, +) / Double(near.count)
        measured[c.id] = (t, c.bytesDone, c.itemsDone)
        if c.samples.count >= 720 {
            c.samples = c.samples.halved()
            sampleGap[c.id] = gap * 2
        }
    }

    /// Fills in files that were not seen, at the average size, so that the totals match what Finder reports.
    static func complete(_ seen: SizeHistogram, files: Int, bytes: Int64) -> SizeHistogram {
        var h = seen
        let n = files - seen.totalCount, left = bytes - seen.totalBytes
        guard left > 0 else { return h }
        if n > 0 {
            let b = SizeHistogram.bucket(left / Int64(n)); h.counts[b] += n; h.bytes[b] += left
        }
        // No files are left, so the largest one is still being written.
        else if let b = h.counts.lastIndex(where: { $0 > 0 }) {
            let size = h.bytes[b] / Int64(h.counts[b])
            h.counts[b] -= 1; h.bytes[b] -= size; h.add(size + left)
        }
        return h
    }

    // MARK: Source file

    /// The source file is visible when Finder copies itself, but not when a system helper does.
    /// The result arrives with a later update.
    private func findSource(_ c: FinderCopy) {
        guard c.sourceFile == nil, !c.currentFile.isEmpty else { return }
        let begins = readings.withLock { r in
            defer { r.isSearching = true }
            return !r.isSearching
        }
        guard begins else { return }
        let id = c.id, name = (c.currentFile as NSString).lastPathComponent, destination = c.destination
        hardware.async { [self] in
            let finder = Processes.own().first { Processes.name($0) == "Finder" }
            let found = finder.flatMap {
                Processes.openFiles($0).first { ($0 as NSString).lastPathComponent == name && !Self.contains(destination, $0) }
            }
            readings.withLock { r in
                r.isSearching = false
                if let found { r.sources[id] = found }
            }
        }
    }
}
