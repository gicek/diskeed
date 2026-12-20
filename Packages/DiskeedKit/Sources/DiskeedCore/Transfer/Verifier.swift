import CryptoKit
import Foundation

public struct VerifyStatus: Sendable, Equatable {
    public enum Phase: Sendable {
        case listing, reading, finished, cancelled, failed

        public var title: String {
            switch self {
            case .listing: localized("Listing files")
            case .reading: localized("Verifying")
            case .finished: localized("Finished")
            case .cancelled: localized("Canceled")
            case .failed: localized("Failed")
            }
        }
    }

    public struct Problem: Identifiable, Hashable, Sendable {
        public enum Kind: String, Sendable { case different, missing, unreadable }
        /// Relative, as in a list of checksums.
        public let path: String
        public let kind: Kind
        /// The numbers or the reason, if there is more to say than the kind.
        public let detail: String?
        public var id: String { path }
    }

    /// At most this many problems are kept. The counts are complete.
    public static let problemLimit = 500

    public var phase = Phase.listing
    public var filesTotal = 0, filesDone = 0
    /// The data of the originals, or of the listed files. A comparison reads it twice.
    public var bytesTotal: Int64 = 0, bytesDone: Int64 = 0
    public var identical = 0, different = 0, missing = 0, unreadable = 0
    /// Files that a copy leaves out on purpose, and items without content to compare.
    public var skipped = 0
    public var problems: [Problem] = []
    public var elapsed = 0.0
    public var rate = 0.0
    public var fatal: String?

    public init() {}

    public var isActive: Bool { phase == .listing || phase == .reading }
    public var problemCount: Int { different + missing + unreadable }
    public var fraction: Double {
        if bytesTotal > 0 { return min(1, Double(bytesDone) / Double(bytesTotal)) }
        return filesTotal > 0 ? Double(filesDone) / Double(filesTotal) : 0
    }
}

/// Reads files and compares their SHA-256 checksums. It only reads: nothing is changed on either side.
public final class Verifier: @unchecked Sendable {
    public struct Pair: Hashable, Sendable {
        public let original: String
        public let copy: String

        public init(original: String, copy: String) {
            self.original = original
            self.copy = copy
        }

        /// The copies of items in a folder, under the names of the originals, as a transfer creates them.
        public static func pairs(_ originals: [String], in folder: String) -> [Pair] {
            originals.map { Pair(original: $0, copy: (folder as NSString).appendingPathComponent(($0 as NSString).lastPathComponent)) }
        }
    }

    public enum Job: Sendable {
        /// Compares each original with its copy, folders with everything in them. What only the copy holds is not looked at.
        case compare([Pair])
        /// Checks the files below a folder against a list of checksums.
        case check(manifest: String, folder: String)
        /// Only creates the checksums of items.
        case digest([String])
    }

    static let threads = 4
    private static let chunk = 4 << 20

    public let job: Job
    private let state = Locked(VerifyStatus())
    private let cancelFlag = Locked(false)
    private let digests = Locked<[Int: String]>([:])
    private var units: [Unit] = []

    private struct Cancelled: Error {}

    /// One file, or one symbolic link.
    private struct Unit {
        let name: String
        var original: String?
        var copy: String?
        var expected: String?
        var size: Int64 = 0
        var isLink = false
    }

    public init(_ job: Job) { self.job = job }

    public var status: VerifyStatus { state.current }
    public func cancel() { cancelFlag.withLock { $0 = true } }

    /// The checksums of the originals, once a comparison or a digest has finished. Sorted by path.
    public var manifest: ChecksumManifest? {
        guard state.current.phase == .finished else { return nil }
        if case .check = job { return nil }
        let found = digests.current
        return ChecksumManifest(units.indices.compactMap { i in found[i].map { .init(path: units[i].name, digest: $0) } })
    }

    /// Blocks until the end, so call it on a background thread.
    @discardableResult
    public func run() -> VerifyStatus {
        let start = now()
        let sleep = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Verifying files")
        defer { ProcessInfo.processInfo.endActivity(sleep) }
        let ticker = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "diskeed.verify.ticker"))
        var last = (t: 0.0, b: Int64(0))
        ticker.schedule(deadline: .now() + 0.5, repeating: 0.5)
        ticker.setEventHandler { [state] in
            let t = now() - start
            state.withLock { s in
                guard s.isActive else { return }
                s.elapsed = t
                let dt = t - last.t
                guard dt > 0.05 else { return }
                let r = Double(s.bytesDone - last.b) / dt
                s.rate = s.rate == 0 ? r : s.rate * 0.5 + r * 0.5
                last = (t, s.bytesDone)
            }
        }
        ticker.resume()
        defer { ticker.cancel() }

        do {
            let paths: [String]
            switch job {
            case .compare(let pairs): paths = pairs.flatMap { [$0.original, $0.copy] }
            case .check(let manifest, let folder): paths = [manifest, folder]
            case .digest(let items): paths = items
            }
            let access = try PathAccess.acquire(paths)
            defer { access.release() }
            try list()
            let units = units
            state.withLock {
                $0.phase = .reading; $0.filesTotal = units.count; $0.bytesTotal = units.reduce(0) { $0 + $1.size }
            }
            try runParallel(units.count, threads: Self.threads, context: { (AlignedBuffer(Self.chunk), AlignedBuffer(Self.chunk)) }) {
                [self] i, buffers in
                try gate()
                try handle(i, units[i], buffers)
            }
            let t = now() - start
            state.withLock {
                $0.phase = .finished; $0.elapsed = t; $0.rate = 0
            }
        } catch is Cancelled {
            state.withLock {
                $0.phase = .cancelled; $0.rate = 0
            }
        } catch {
            state.withLock {
                $0.phase = .failed; $0.rate = 0; $0.fatal = error.localizedDescription
            }
        }
        return state.current
    }

    private func gate() throws { if cancelFlag.current { throw Cancelled() } }

    private func report(_ path: String, _ kind: VerifyStatus.Problem.Kind, _ detail: String? = nil) {
        state.withLock { s in
            switch kind {
            case .different: s.different += 1
            case .missing: s.missing += 1
            case .unreadable: s.unreadable += 1
            }
            if s.problems.count < VerifyStatus.problemLimit { s.problems.append(.init(path: path, kind: kind, detail: detail)) }
        }
    }

    // MARK: Listing

    private func list() throws {
        units = []
        switch job {
        case .compare(let pairs):
            try checkNames(pairs.map(\.original))
            for p in pairs {
                let copy = trimmedPath(p.copy)
                try add(trimmedPath(p.original), copy: copy, listed: fileSystemName(copy) == FileSystem.smb)
            }
        case .digest(let paths):
            try checkNames(paths)
            for p in paths { try add(trimmedPath(p), copy: nil, listed: false) }
        case .check(let file, let folder):
            let data = try Data(contentsOf: URL(fileURLWithPath: file))
            let manifest = try ChecksumManifest(text: String(decoding: data, as: UTF8.self))
            let listed = fileSystemName(folder) == FileSystem.smb
            for e in manifest.entries {
                var st = stat()
                let path = Self.form((folder as NSString).appendingPathComponent(e.path), listed: listed)
                let size = stat(path, &st) == 0 ? Int64(st.st_size) : 0
                units.append(Unit(name: e.path, copy: path, expected: e.digest, size: size))
            }
        }
        units.sort { $0.name < $1.name }
    }

    /// The name of an item is its path in the results and in a list of checksums, which needs each path once.
    private func checkNames(_ paths: [String]) throws {
        var names = Set<String>()
        for path in paths {
            let name = (trimmedPath(path) as NSString).lastPathComponent
            if !names.insert(name).inserted { throw Failure(text: localized("Several items are named “\(name)”. Verify them separately.")) }
        }
    }

    private struct Failure: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    /// See `listedForm`: an SMB volume finds a copy only by the form in which it lists the name.
    private static func form(_ path: String, listed: Bool) -> String { listed ? listedForm(path) : path }

    private func add(_ original: String, copy: String?, listed: Bool) throws {
        var st = stat()
        let name = (original as NSString).lastPathComponent
        guard lstat(original, &st) == 0 else {
            let e = POSIXFailure("Reading failed")
            report(name, e.code == ENOENT ? .missing : .unreadable, Fmt.labeled(localized("Original"), e.localizedDescription))
            return
        }
        switch st.st_mode & S_IFMT {
        case S_IFDIR: try walk(original, copy, name, BulkReader(), listed: listed)
        case S_IFREG: units.append(Unit(name: name, original: original, copy: copy, size: Int64(st.st_size)))
        case S_IFLNK: units.append(Unit(name: name, original: original, copy: copy, isLink: true))
        default: state.withLock { $0.skipped += 1 }
        }
    }

    private func walk(_ original: String, _ copy: String?, _ name: String, _ reader: BulkReader, listed: Bool) throws {
        try gate()
        let entries: [DirEntry]
        do { entries = try reader.list(original) } catch {
            report(name + "/", .unreadable, Fmt.labeled(localized("Original"), error.localizedDescription))
            return
        }
        for e in entries {
            let o = original + "/" + e.name, c = copy.map { Self.form($0 + "/" + e.name, listed: listed) }, n = name + "/" + e.name
            switch e.kind {
            case .directory: try walk(o, c, n, reader, listed: listed)
            case .file: units.append(Unit(name: n, original: o, copy: c, size: e.logical))
            case .symlink: units.append(Unit(name: n, original: o, copy: c, isLink: true))
            case .other: state.withLock { $0.skipped += 1 }
            }
        }
    }

    // MARK: Reading

    private func handle(_ index: Int, _ u: Unit, _ buffers: (AlignedBuffer, AlignedBuffer)) throws {
        var counted: Int64 = 0
        defer {
            // The progress counts the whole file, whether or not it had to be read to the end.
            let rest = u.size - counted
            state.withLock {
                $0.filesDone += 1; $0.bytesDone += rest
            }
        }
        let progress: (Int) -> Void = { [state] n in state.withLock { $0.bytesDone += Int64(n) } }

        if let expected = u.expected, let path = u.copy {
            // A list of checksums.
            do {
                let found = try digest(path, buffers.0, follow: true) {
                    counted += Int64($0); progress($0)
                }
                if found == expected { state.withLock { $0.identical += 1 } } else { report(u.name, .different) }
            } catch let e as POSIXFailure where e.code == ENOENT || e.code == ENOTDIR {
                if isLeftOut(u.name) { state.withLock { $0.skipped += 1 } } else { report(u.name, .missing) }
            } catch let e as POSIXFailure {
                report(u.name, .unreadable, e.localizedDescription)
            }
            return
        }
        guard let original = u.original else { return }
        guard let copy = u.copy else {
            // Checksums only. A link has no content of its own.
            if u.isLink { state.withLock { $0.skipped += 1 }; return }
            do {
                let found = try digest(original, buffers.0, follow: false) {
                    counted += Int64($0); progress($0)
                }
                digests.withLock { $0[index] = found }
            } catch let e as POSIXFailure {
                report(u.name, .unreadable, e.localizedDescription)
            }
            return
        }

        var st = stat()
        guard lstat(copy, &st) == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                if isLeftOut(u.name) { state.withLock { $0.skipped += 1 } } else { report(u.name, .missing) }
            } else {
                report(u.name, .unreadable, Fmt.labeled(localized("Copy"), POSIXFailure("Reading failed", code: code).localizedDescription))
            }
            return
        }
        if u.isLink {
            let a = Self.target(original), b = Self.target(copy)
            if a != nil, a == b { state.withLock { $0.identical += 1 } } else { report(u.name, .different) }
            return
        }
        guard st.st_mode & S_IFMT == S_IFREG else { report(u.name, .different); return }
        if Int64(st.st_size) != u.size {
            // The unit and not the word, which would need a singular for both numbers.
            report(u.name, .different, localized("\(Fmt.count(Int(st.st_size))) B instead of \(Fmt.count(Int(u.size))) B"))
            return
        }

        // Both sides at once. On two disks this takes half the time. The progress follows the slower side: what only one
        // side has read is not compared yet.
        let read = Locked((original: Int64(0), copy: Int64(0), counted: Int64(0)))
        let advance: @Sendable (Int, Bool) -> Void = { [state] n, isCopy in
            let more = read.withLock { r in
                if isCopy { r.copy += Int64(n) } else { r.original += Int64(n) }
                let more = min(r.original, r.copy) - r.counted
                r.counted += more
                return more
            }
            if more > 0 { state.withLock { $0.bytesDone += more } }
        }
        let other = Locked<Result<String, Error>?>(nil), group = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: group) { [self] in
            let r = Result { try digest(copy, buffers.1, follow: false) { advance($0, true) } }
            other.withLock { $0 = r }
        }
        let first = Result { try digest(original, buffers.0, follow: false) { advance($0, false) } }
        group.wait()
        counted = read.current.counted
        let second = other.current ?? .failure(Cancelled())
        switch (first, second) {
        case (.success(let a), .success(let b)):
            digests.withLock { $0[index] = a }
            if a == b { state.withLock { $0.identical += 1 } } else { report(u.name, .different) }
        case (.failure(let e), _), (_, .failure(let e)):
            if e is Cancelled { throw e }
            let side = if case .failure = first { localized("Original") } else { localized("Copy") }
            if case .success(let a) = first { digests.withLock { $0[index] = a } }
            report(u.name, .unreadable, Fmt.labeled(side, e.localizedDescription))
        }
    }

    /// A transfer leaves files such as `.DS_Store` out on purpose, so they are not missing in a copy.
    private func isLeftOut(_ name: String) -> Bool { name.split(separator: "/").contains { SystemFiles.contains(String($0)) } }

    private static func target(_ link: String) -> String? { linkTarget(link) }

    /// Reads past the cache, so that the result tells what the disk holds.
    private func digest(_ path: String, _ buffer: AlignedBuffer, follow: Bool, _ progress: (Int) -> Void) throws -> String {
        try gate()
        return Self.hex(
            try sha256(of: path, buffer, follow: follow) {
                progress($0)
                try gate()
            })
    }

    static func hex(_ bytes: some Sequence<UInt8>) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        for b in bytes { out.append(digits[Int(b >> 4)]); out.append(digits[Int(b & 15)]) }
        return String(decoding: out, as: UTF8.self)
    }
}
