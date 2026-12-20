import CryptoKit
import Foundation

/// A reservation shared by the app and CLI for the current user. Resolve paths before taking the lock so a slow disk cannot block unrelated work.
public final class PathAccess: Sendable {
    private struct Path: Sendable {
        let name: String
        let identity: FileIdentity?
        let ancestors: [FileIdentity]

        init(_ path: String) {
            name = trimmedPath((path as NSString).resolvingSymlinksInPath)
            identity = FileIdentity(path)
            var ids: [FileIdentity] = []
            var current = name
            while !current.isEmpty {
                if let id = FileIdentity(current) { ids.append(id) }
                let parent = (current as NSString).deletingLastPathComponent
                if parent == current { break }
                current = parent
            }
            ancestors = ids
        }

        func overlaps(_ other: Path) -> Bool {
            contains(other) || other.contains(self)
        }

        private func contains(_ other: Path) -> Bool {
            name == other.name || other.name.hasPrefix(name == "/" ? "/" : name + "/")
                || identity.map { other.ancestors.contains($0) } == true
        }
    }

    /// Store digests only. A path intersects another when either root occurs in the other's ancestor set.
    private struct Claim: Codable {
        var roots = Set<Data>()
        var ancestors = Set<Data>()
        let deleting: Bool

        init(_ paths: [String], deleting: Bool) {
            self.deleting = deleting
            func digest(_ key: String) -> Data { Data(SHA256.hash(data: Data(key.precomposedStringWithCanonicalMapping.utf8))) }
            func identity(_ id: FileIdentity) -> Data { digest("i:\(id.device):\(id.file)") }
            for path in paths {
                let item = Path(path)
                if let id = item.identity { roots.insert(identity(id)) }
                ancestors.formUnion(item.ancestors.map(identity))
                for name in Set([item.name, trimmedPath(path)]) {
                    roots.insert(digest("p:" + name))
                    var current = name
                    while !current.isEmpty {
                        ancestors.insert(digest("p:" + current))
                        let parent = (current as NSString).deletingLastPathComponent
                        if parent == current { break }
                        current = parent
                    }
                }
            }
            ancestors.formUnion(roots)
        }

        func conflicts(_ other: Claim) -> Bool {
            (deleting || other.deleting) && (!roots.isDisjoint(with: other.ancestors) || !other.roots.isDisjoint(with: ancestors))
        }
    }

    /// Use the same containment rules for preflight checks and live reservations.
    static func overlaps(_ path: String, _ others: [String]) -> Bool {
        guard !others.isEmpty else { return false }
        let item = Path(path)
        return others.contains { item.overlaps(Path($0)) }
    }

    private let handle: Locked<Int32>
    private let file: String

    private init(fd: Int32, file: String) {
        handle = Locked(fd)
        self.file = file
    }

    public static func acquire(_ paths: [String], deleting: Bool = false) throws -> PathAccess {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("com.gicek.diskeed.claims", isDirectory: true)
        return try acquire(paths, deleting: deleting, directory: directory)
    }

    static func acquire(_ paths: [String], deleting: Bool, directory: URL) throws -> PathAccess {
        let claim = Claim(paths, deleting: deleting)
        let data = try JSONEncoder().encode(claim)
        let folder = directory.path
        if mkdir(folder, 0o700) != 0 && errno != EEXIST { throw POSIXFailure("The item could not be read") }
        var st = stat()
        guard lstat(folder, &st) == 0, st.st_mode & S_IFMT == S_IFDIR, st.st_uid == geteuid(), st.st_mode & 0o077 == 0 else {
            throw POSIXFailure("The item could not be read", code: EACCES)
        }
        // Serialize admission only. An interrupted process loses its file lock automatically.
        let gate = open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard gate >= 0 else { throw POSIXFailure("The item could not be read") }
        defer { close(gate) }
        guard flock(gate, LOCK_EX) == 0 else { throw POSIXFailure("The item could not be read") }
        for name in try FileManager.default.contentsOfDirectory(atPath: folder) where UUID(uuidString: name) != nil {
            let path = folder + "/" + name
            let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            if fd < 0 && errno == ENOENT { continue }
            guard fd >= 0 else { throw POSIXFailure("The item could not be read") }
            let other = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            defer { close(fd) }
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                if matchesSingleFile(fd, path), let old = try other.readToEnd(), (try? JSONDecoder().decode(Claim.self, from: old)) != nil {
                    unlink(path)
                }
                continue
            }
            guard errno == EWOULDBLOCK, let contents = try other.readToEnd(),
                !claim.conflicts(try JSONDecoder().decode(Claim.self, from: contents))
            else { throw POSIXFailure("The item could not be read", code: EBUSY) }
        }
        let path = folder + "/" + UUID().uuidString
        let fd = open(path, O_CREAT | O_EXCL | O_EXLOCK | O_CLOEXEC | O_WRONLY, 0o600)
        guard fd >= 0 else { throw POSIXFailure("The item could not be read") }
        let access = PathAccess(fd: fd, file: path)
        try data.withUnsafeBytes { bytes in
            if let ptr = bytes.baseAddress { try writeFully(fd, ptr, bytes.count) }
        }
        return access
    }

    public func release() {
        handle.withLock { fd in
            guard fd >= 0 else { return }
            if matchesSingleFile(fd, file) { unlink(file) }
            close(fd)
            fd = -1
        }
    }
    deinit { release() }
}
