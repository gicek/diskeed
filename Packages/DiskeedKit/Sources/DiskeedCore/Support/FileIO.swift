import CryptoKit
import Foundation

/// A failed system call, with a description of what it was for.
public struct POSIXFailure: LocalizedError {
    public let code: Int32
    public let operation: String

    /// `errno` is read before the text is looked up, because the lookup may change it.
    public init(_ operation: String.LocalizationValue, code: Int32 = errno) {
        self.code = code
        self.operation = localized(operation)
    }

    public var errorDescription: String? {
        // Foundation translates the reason, strerror does not.
        let reason = NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedFailureReason
        return Fmt.labeled(operation, reason ?? String(cString: strerror(code)))
    }
}

extension String {
    /// Reads a C buffer that ends with a zero.
    init(cBuffer buffer: [CChar]) {
        self.init(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}

/// A page-aligned buffer. F_NOCACHE only bypasses the cache when the memory is aligned.
final class AlignedBuffer: @unchecked Sendable {
    let ptr: UnsafeMutableRawPointer
    let size: Int

    init(_ size: Int, random: Bool = false) {
        self.size = size
        ptr = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16384)
        if random { arc4random_buf(ptr, size) }
    }

    deinit { ptr.deallocate() }
}

func writeFully(_ fd: Int32, _ pointer: UnsafeRawPointer, _ count: Int) throws {
    var offset = 0
    while offset < count {
        let n = write(fd, pointer + offset, count - offset)
        if n < 0 {
            if errno == EINTR { continue }
            throw POSIXFailure("Writing failed")
        }
        if n == 0 { throw POSIXFailure("Writing failed", code: EIO) }
        offset += n
    }
}

/// Reads until the buffer is full or the file ends.
func readUpTo(_ fd: Int32, _ pointer: UnsafeMutableRawPointer, _ count: Int) throws -> Int {
    var offset = 0
    while offset < count {
        let n = read(fd, pointer + offset, count - offset)
        if n < 0 {
            if errno == EINTR { continue }
            throw POSIXFailure("Reading failed")
        }
        if n == 0 { break }
        offset += n
    }
    return offset
}

/// The SHA-256 value of a file, read past the cache, so that it tells what the disk holds. `each` gets the size of every
/// block that was read, and ends the reading by throwing.
func sha256(of path: String, _ buffer: AlignedBuffer, follow: Bool, each: (Int) throws -> Void) throws -> SHA256.Digest {
    let fd = open(path, O_RDONLY | O_CLOEXEC | (follow ? 0 : O_NOFOLLOW))
    guard fd >= 0 else { throw POSIXFailure("Reading failed") }
    defer { close(fd) }
    _ = fcntl(fd, F_NOCACHE, 1)
    var hash = SHA256()
    while true {
        let n = try readUpTo(fd, buffer.ptr, buffer.size)
        if n == 0 { break }
        hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer.ptr, count: n))
        try each(n)
    }
    return hash.finalize()
}

/// The target of a symbolic link, as it is stored. Nil if the path is not a link.
func linkTarget(_ path: String) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
    return readlink(path, &buffer, Int(PATH_MAX)) >= 0 ? String(cBuffer: buffer) : nil
}

/// A path without slashes at its end.
func trimmedPath(_ path: String) -> String {
    var p = path
    while p.count > 1, p.hasSuffix("/") { p.removeLast() }
    return p
}

/// The type of the file system of a path, such as "apfs" or "smbfs". Nil if the path does not exist.
func fileSystemName(_ path: String) -> String? {
    var fs = statfs()
    guard statfs(path, &fs) == 0 else { return nil }
    return withUnsafeBytes(of: &fs.f_fstypename) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
}

/// What a path leads to, whatever its spelling: paths can differ in case, or lead through links to the same item.
struct FileIdentity: Equatable {
    let device: dev_t
    let file: ino_t

    /// Nil if nothing is there. Symbolic links are followed.
    init?(_ path: String) {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        device = st.st_dev; file = st.st_ino
    }

    /// Whether `path` is `folder` or lies inside it.
    static func contains(_ folder: String, _ path: String) -> Bool {
        guard let outer = FileIdentity(folder) else { return false }
        var current = (path as NSString).resolvingSymlinksInPath
        while true {
            if FileIdentity(current) == outer { return true }
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current || parent.isEmpty { return false }
            current = parent
        }
    }
}

/// The path in the form in which macOS lists names on SMB volumes, with accents as separate characters.
///
/// Once a folder was listed, macOS does not find an existing file by the other form of its name, but renaming to that form still
/// replaces the file. Existing files are therefore only safe if every path on such a volume has this form.
func listedForm(_ path: String) -> String {
    var buffer = [CChar](repeating: 0, count: 4 * Int(PATH_MAX))
    return (path as NSString).getFileSystemRepresentation(&buffer, maxLength: buffer.count) ? String(cBuffer: buffer) : path
}

/// Whether files can be created in a folder. Servers may report wrong permissions, so a refusal is checked with a temporary file.
func canCreateFiles(in folder: String, network: Bool) -> Bool {
    if access(folder, W_OK) == 0 { return true }
    guard network else { return false }
    let path = folder + "/" + CopyEngine.temporaryName(network: true)
    let fd = open(path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
    guard fd >= 0 else { return false }
    close(fd)
    return unlink(path) == 0
}

/// Whether a volume stores extended attributes itself. On others, such as exFAT, macOS puts them in ._ files.
func supportsExtendedAttributes(_ path: String) -> Bool { volumeSupports(VOL_CAP_INT_EXTENDED_ATTR, path) ?? true }

/// Whether the volume of a path has a capability of the interface, `VOL_CAP_INT_…`. Nil if the volume cannot be asked.
func volumeSupports(_ capability: Int32, _ path: String) -> Bool? {
    volumeCapabilities(path).map { $0.capabilities.1 & $0.valid.1 & UInt32(bitPattern: capability) != 0 }
}

/// Whether names that differ only in case are different items on the volume of a path. Nil if the volume cannot be asked.
func volumeIsCaseSensitive(_ path: String) -> Bool? {
    volumeCapabilities(path).flatMap {
        let bit = UInt32(bitPattern: VOL_CAP_FMT_CASE_SENSITIVE)
        return $0.valid.0 & bit != 0 ? $0.capabilities.0 & bit != 0 : nil
    }
}

/// The first group holds the capabilities of the format, the second those of the interface.
private func volumeCapabilities(_ path: String) -> vol_capabilities_attr_t? {
    struct Reply { var length: UInt32 = 0; var capabilities = vol_capabilities_attr_t() }
    var fs = statfs(), reply = Reply(), list = attrlist()
    guard statfs(path, &fs) == 0 else { return nil }
    let root = withUnsafeBytes(of: &fs.f_mntonname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
    list.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_CAPABILITIES)
    guard getattrlist(root, &list, &reply, MemoryLayout<Reply>.size, 0) == 0 else { return nil }
    return reply.capabilities
}

/// The path must still name the open regular file, with no other hard links.
func matchesSingleFile(_ fd: Int32, _ path: String, requireEmpty: Bool = false) -> Bool {
    var a = stat(), b = stat()
    return fstat(fd, &a) == 0 && a.st_mode & S_IFMT == S_IFREG && a.st_nlink == 1 && lstat(path, &b) == 0 && a.st_dev == b.st_dev
        && a.st_ino == b.st_ino && (!requireEmpty || (a.st_ino != 0 && a.st_size == 0 && b.st_size == 0))
}
