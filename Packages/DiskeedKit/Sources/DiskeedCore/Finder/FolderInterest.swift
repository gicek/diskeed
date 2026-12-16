/// Chooses the folders whose progress is worth subscribing to, from the items that appear in the file system.
///
/// A busy folder, such as the one of a build, reports new items all the time. Each folder is handed on once, and again
/// only after `repeatInterval`, which keeps its subscription alive without any work for the events in between.
struct FolderInterest {
    /// Much shorter than the time after which an unused subscription ends, so that a folder in use never loses it.
    static let repeatInterval = 15.0
    /// The folders that one batch of events may add. Shallow ones come first, since Finder reports a copy for the item
    /// that was chosen and for the folder that holds it.
    static let foldersPerBatch = 24, limit = 32
    private static let remembered = 1024

    private var handedOn: [String: Double] = [:]

    /// The folders, and those above them, that were not handed on lately. The shortest paths come first.
    mutating func take(_ folders: Set<String>, at time: Double) -> [String] {
        var wanted = Set<String>()
        for folder in folders.sorted(by: Self.isShallower).prefix(Self.foldersPerBatch) {
            var path = folder
            // A folder is handed on together with the folders above it, so those of a recent one are recent too.
            while path.utf8.count > 1, !isRecent(path, time), wanted.insert(path).inserted { path = Self.parent(path) }
        }
        let list = Array(wanted.sorted(by: Self.isShallower).prefix(Self.limit))
        for path in list { handedOn[path] = time }
        if handedOn.count > Self.remembered { handedOn = handedOn.filter { isRecent($0.key, time) } }
        return list
    }

    /// The subscription of a folder ended, so the folder is handed on again when an item appears in it.
    mutating func forget(_ folder: String) { handedOn[folder] = nil }

    private func isRecent(_ path: String, _ time: Double) -> Bool { handedOn[path].map { time - $0 < Self.repeatInterval } ?? false }

    private static func isShallower(_ a: String, _ b: String) -> Bool {
        a.utf8.count != b.utf8.count ? a.utf8.count < b.utf8.count : a < b
    }

    /// The folder that holds an item: "/a" for "/a/b" and "/" for "/a". Reads bytes only, which is what makes it fit for
    /// every event of the file system.
    static func parent(_ path: String) -> String { String(split(path).folder) }

    /// The folder of an item, and whether the item is a "._" file, which macOS writes beside a file to hold its metadata.
    static func split(_ path: String) -> (folder: Substring, isSidecar: Bool) {
        let bytes = path.utf8
        guard let slash = bytes.lastIndex(of: UInt8(ascii: "/")) else { return ("", false) }
        let name = bytes[bytes.index(after: slash)...]
        let isSidecar = name.starts(with: [UInt8(ascii: "."), UInt8(ascii: "_")])
        return (slash == bytes.startIndex ? path[...slash] : path[..<slash], isSidecar)
    }
}
