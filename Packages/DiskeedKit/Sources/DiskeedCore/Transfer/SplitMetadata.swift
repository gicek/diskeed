import Foundation

/// Metadata that a destination without extended attributes can only store in ._ files.
public struct SplitMetadata: Sendable, Equatable {
    /// New files and folders that need a ._ file.
    public var items = 0
    /// Items with tags, comments, custom icons or resource forks, which a user may miss in the copy.
    public var personal = 0
    /// Estimated space of the ._ files, rounded up to clusters.
    public var bytes: Int64 = 0

    /// macOS adds this attribute to files by itself. It means nothing on another disk.
    private static let automatic = "com.apple.provenance"
    /// The usual size of a ._ file without a resource fork.
    private static let baseSize: Int64 = 4096
    /// The property list that is left when the last tag is removed.
    private static let emptyList = 42

    mutating func add(_ path: String, cluster: Int64) {
        guard let names = Self.names(path), Self.isWorthKeeping(names) else { return }
        func size(_ name: String) -> Int { max(0, getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)) }
        let fork = names.contains("com.apple.ResourceFork") ? size("com.apple.ResourceFork") : 0
        items += 1
        bytes += (Self.baseSize + Int64(fork) + cluster - 1) / cluster * cluster
        if fork > 0
            || ["com.apple.metadata:_kMDItemUserTags", "com.apple.metadata:kMDItemFinderComment"]
                .contains(where: { names.contains($0) && size($0) > Self.emptyList })
        {
            personal += 1
        }
    }

    /// Whether an item has metadata other than what macOS adds by itself. If it cannot be read, the answer is yes.
    /// ACLs do not count, because macOS does not store them in ._ files.
    static func isWorthKeeping(_ path: String) -> Bool { names(path).map(isWorthKeeping) ?? true }
    /// The same for an open file.
    static func isWorthKeeping(_ fd: Int32) -> Bool { names { flistxattr(fd, $0, $1, 0) }.map(isWorthKeeping) ?? true }

    private static func isWorthKeeping(_ names: [String]) -> Bool { names.contains { $0 != automatic } }

    private static func names(_ path: String) -> [String]? { names { listxattr(path, $0, $1, XATTR_NOFOLLOW) } }

    /// The names of the extended attributes that `list` writes to a buffer of the given size.
    private static func names(_ list: (UnsafeMutablePointer<CChar>, Int) -> Int) -> [String]? {
        var buffer = [CChar](repeating: 0, count: 1024)
        var n = list(&buffer, buffer.count)
        if n < 0, errno == ERANGE {
            buffer = [CChar](repeating: 0, count: 1 << 16)
            n = list(&buffer, buffer.count)
        }
        guard n >= 0 else { return nil }
        return buffer[0..<n].split(separator: 0).map { String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self) }
    }
}

extension CopyPlan {
    /// Whether to ask before the copy creates ._ files: they take up much space compared with the content, or no longer fit.
    public var shouldAskAboutMetadata: Bool {
        if splitMetadata.bytes >= 100_000_000, Double(splitMetadata.bytes) >= Double(allocatedBytes) * 0.05 { return true }
        guard let free = targetVolume?.available, splitMetadata.bytes > 0 else { return false }
        return allocatedBytes <= free && allocatedBytes + splitMetadata.bytes > free
    }
}
