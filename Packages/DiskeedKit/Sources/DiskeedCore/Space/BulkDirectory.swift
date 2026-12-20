import Foundation

public struct DirEntry: Sendable {
    public enum Kind: Sendable { case file, directory, symlink, other }
    public var name: String
    public var kind: Kind
    public var device: Int32
    public var fileID: UInt64
    public var links: UInt32
    public var logical: Int64
    public var allocated: Int64
    public var modified: Double
    public var flags: UInt32
    /// An iCloud placeholder whose content is not on this Mac.
    public var dataless: Bool { flags & UInt32(SF_DATALESS) != 0 }
}

/// Opens one directory at a time and closes it once it is read. See Space in docs/ARCHITECTURE.md for the reason.
final class BulkReader {
    private var buffer = AlignedBuffer(256 * 1024)
    /// The device of the directory that was listed last. It differs from that of the entry in the parent folder if another
    /// volume is mounted there.
    private(set) var device: Int32?

    func list(_ path: String) throws -> [DirEntry] {
        do { return try bulk(path) } catch let e as POSIXFailure {
            switch e.code {
            case ERANGE:
                buffer = AlignedBuffer(buffer.size * 4)
                return try bulk(path)
            case ENOTSUP, EINVAL:
                return try fallback(path)
            default: throw e
            }
        }
    }

    private func bulk(_ path: String) throws -> [DirEntry] {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXFailure("The folder could not be opened") }
        defer { close(fd) }
        var st = stat()
        device = fstat(fd, &st) == 0 ? st.st_dev : nil
        var al = attrlist()
        al.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        al.commonattr =
            attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(bitPattern: ATTR_CMN_ERROR)
            | attrgroup_t(
                bitPattern: ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME
                    | ATTR_CMN_FLAGS | ATTR_CMN_FILEID)
        al.fileattr = attrgroup_t(bitPattern: ATTR_FILE_LINKCOUNT | ATTR_FILE_TOTALSIZE | ATTR_FILE_ALLOCSIZE | ATTR_FILE_DATALENGTH)
        var out: [DirEntry] = []
        while true {
            let n = getattrlistbulk(fd, &al, buffer.ptr, buffer.size, UInt64(FSOPT_PACK_INVAL_ATTRS))
            if n == 0 { return out }
            if n < 0 { if errno == EINTR { continue }; throw POSIXFailure("The folder could not be read") }
            // Let the array grow by itself. Reserving the exact size for each batch copies it every time, and the freed blocks
            // of a folder with 100,000 items add up to more than 1 GB.
            var rec = UnsafeRawPointer(buffer.ptr)
            let end = rec + buffer.size
            for _ in 0..<n {
                guard rec + 4 <= end else { throw POSIXFailure("The folder could not be read", code: EIO) }
                let len = Int(rec.loadUnaligned(as: UInt32.self))
                guard len >= 4, rec + len <= end else { throw POSIXFailure("The folder could not be read", code: EIO) }
                // An entry without the common attributes cannot be read and is left out.
                if len < Self.commonSize { rec += len; continue }
                let returned = (rec + 4).loadUnaligned(as: attribute_set_t.self)
                var p = rec + 4 + MemoryLayout<attribute_set_t>.size
                func take<T>(_ t: T.Type) -> T {
                    defer { p += MemoryLayout<T>.size }
                    return p.loadUnaligned(as: T.self)
                }
                let err = take(UInt32.self)
                let nameBase = p
                let ref = take(attrreference_t.self)
                let dev = take(Int32.self), type = take(UInt32.self)
                let mt = take(timespec.self), flags = take(UInt32.self), fid = take(UInt64.self)
                // Folders come without the attributes of files. The length alone does not tell: a long name makes a record
                // of a folder as long as one of a file.
                let isFile = returned.fileattr != 0 && len >= Self.commonSize + Self.fileSize
                let links = isFile ? take(UInt32.self) : 1, total = isFile ? take(Int64.self) : 0
                let alloc = isFile ? take(Int64.self) : 0, data = isFile ? take(Int64.self) : 0
                // The total includes the resource fork, but `stat` and a copy of the data do not.
                let hasDataLength = returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0
                let nameStart = nameBase + Int(ref.attr_dataoffset)
                guard nameStart >= rec, nameStart + Int(ref.attr_length) <= rec + len else { rec += len; continue }
                // Up to the zero that ends the name, and never past the length that the record states.
                let name = String(
                    decoding: UnsafeRawBufferPointer(start: nameStart, count: Int(ref.attr_length)).prefix { $0 != 0 }, as: UTF8.self)
                if err == 0 {
                    let kind: DirEntry.Kind =
                        type == VREG.rawValue
                        ? .file
                        : type == VDIR.rawValue
                            ? .directory
                            : type == VLNK.rawValue ? .symlink : .other
                    out.append(
                        DirEntry(
                            name: name, kind: kind, device: dev, fileID: fid, links: links,
                            logical: kind == .directory ? 0 : hasDataLength ? data : total,
                            allocated: kind == .directory ? 0 : alloc,
                            modified: Double(mt.tv_sec) + Double(mt.tv_nsec) / 1e9, flags: flags))
                }
                rec += len
            }
        }
    }

    /// The length, the returned attributes, the error and the fixed part of the common attributes that `bulk` asks for.
    private static let commonSize =
        4 + MemoryLayout<attribute_set_t>.size + 4 + MemoryLayout<attrreference_t>.size + 4 + 4 + MemoryLayout<timespec>.size + 4 + 8
    /// The attributes of files that `bulk` asks for.
    private static let fileSize = 4 + 8 + 8 + 8

    private func fallback(_ path: String) throws -> [DirEntry] {
        guard let d = opendir(path) else { throw POSIXFailure("The folder could not be opened") }
        defer { closedir(d) }
        var st = stat()
        device = fstat(dirfd(d), &st) == 0 ? st.st_dev : nil
        var out: [DirEntry] = []
        while let e = readdir(d) {
            let name = withUnsafePointer(to: &e.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: 1024) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            if let x = DirEntry.stat(path + "/" + name, name: name) { out.append(x) }
        }
        return out
    }
}

extension DirEntry {
    static func stat(_ path: String, name: String? = nil) -> DirEntry? {
        var st = Darwin.stat()
        guard lstat(path, &st) == 0 else { return nil }
        let m = st.st_mode & S_IFMT
        let kind: Kind = m == S_IFREG ? .file : m == S_IFDIR ? .directory : m == S_IFLNK ? .symlink : .other
        return DirEntry(
            name: name ?? (path as NSString).lastPathComponent, kind: kind, device: st.st_dev,
            fileID: st.st_ino, links: UInt32(st.st_nlink),
            logical: kind == .directory ? 0 : st.st_size,
            allocated: kind == .directory ? 0 : st.st_blocks * 512,
            modified: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9,
            flags: st.st_flags)
    }
}

/// Keeps the current thread from downloading iCloud placeholders.
func disableMaterializationOnThisThread() {
    _ = setiopolicy_np(
        IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
        IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
}
