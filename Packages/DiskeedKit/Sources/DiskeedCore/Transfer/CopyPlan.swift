import Foundation

/// What happens to files with the same name.
public enum ConflictPolicy: CaseIterable, Sendable {
    case smart, skip, overwrite

    public var title: String {
        switch self {
        case .smart: localized("Skip identical, keep both otherwise")
        case .skip: localized("Skip all")
        case .overwrite: localized("Overwrite")
        }
    }
}

public struct CopyItem: Sendable {
    /// The folder that contains the source. All items of a source share this string.
    let base: String
    public let relative: String
    public let kind: DirEntry.Kind
    public let size: Int64
    public let modified: Double
    /// Built on demand, because a second path per item takes up much memory in a large copy.
    public var source: String { base + "/" + relative }
}

public struct CopyPlan: Sendable {
    public var sources: [String] = []
    public var destination = ""
    public var directories: [CopyItem] = []
    public var files: [CopyItem] = []
    public var histogram = SizeHistogram()
    public var sourceVolume: VolumeInfo?
    public var targetVolume: VolumeInfo?
    public var conflicts = 0
    public var datalessBytes: Int64 = 0
    public var datalessCount = 0
    /// Expected space on the destination, rounded up to clusters.
    public var allocatedBytes: Int64 = 0
    /// Empty if the destination stores metadata itself.
    public var splitMetadata = SplitMetadata()
    public var problems: [String] = []
    public var warnings: [String] = []

    public var totalBytes: Int64 { histogram.totalBytes }
    public var sameDisk: Bool {
        guard let sourceVolume, let targetVolume else { return false }
        return sourceVolume.sharesDisk(with: targetVolume)
    }
    public var canClone: Bool { sourceVolume?.id == targetVolume?.id && targetVolume?.fileSystem == "apfs" }
    /// Frees the list of items after the copy. The totals stay for the result page, but the plan cannot be used again.
    public mutating func discardItems() { files = []; directories = [] }
    public var isReady: Bool { problems.isEmpty && !(files.isEmpty && directories.isEmpty) }
}

public enum CopyPlanner {
    /// Checks the file header, since users may name their own files ._something.
    static func isAppleDouble(_ path: String) -> Bool {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var magic: UInt32 = 0
        return read(fd, &magic, 4) == 4 && UInt32(bigEndian: magic) == 0x0005_1607
    }

    public static func plan(
        sources: [String], destination: String, volumes: [VolumeInfo],
        isCancelled: () -> Bool = { false }
    ) -> CopyPlan {
        var p = CopyPlan()
        p.sources = sources
        p.destination = (destination as NSString).resolvingSymlinksInPath
        func volume(_ path: String) -> VolumeInfo? {
            VolumeInspector.volume(for: path, in: volumes) ?? VolumeInspector.hiddenVolume(for: path)
        }
        p.targetVolume = volume(p.destination)
        p.sourceVolume = sources.first.flatMap(volume)
        let targetIsSMB = p.targetVolume?.fileSystem == "smbfs"
        let reader = BulkReader()
        let cluster = Int64(max(512, p.targetVolume?.blockSize ?? 4096))
        let splitsMetadata = !["apfs", "hfs"].contains(p.sourceVolume?.fileSystem ?? "apfs")
        let countsMetadata = !supportsExtendedAttributes(p.destination)
        // The block size of a network volume is a transfer size, not the size of its clusters.
        let metadataCluster = p.targetVolume?.kind == .network ? 4096 : cluster
        var special = 0, unreadable = 0, names = Set<String>()

        func add(_ e: DirEntry, _ path: String, _ base: String, _ rel: String, mayExist: Bool = true, mayHaveMetadata: Bool = true) -> Bool
        {
            // Nothing exists in a new folder. Asking for every file takes long on a network volume.
            let exists = mayExist && access(targetIsSMB ? listedForm(p.destination + "/" + rel) : p.destination + "/" + rel, F_OK) == 0
            if countsMetadata, mayHaveMetadata, !exists, e.kind != .other { p.splitMetadata.add(path, cluster: metadataCluster) }
            let item = CopyItem(
                base: base, relative: rel, kind: e.kind, size: e.kind == .file ? e.logical : 0,
                modified: e.modified)
            switch e.kind {
            case .directory: p.directories.append(item)
            case .file, .symlink:
                p.files.append(item)
                if e.kind == .file {
                    p.histogram.add(e.logical)
                    p.allocatedBytes += (e.logical + cluster - 1) / cluster * cluster
                    if e.dataless { p.datalessBytes += e.logical; p.datalessCount += 1 }
                }
                if exists { p.conflicts += 1 }
            case .other: special += 1
            }
            return exists
        }

        for s in sources {
            var src = p.sourceVolume?.fileSystem == "smbfs" ? listedForm(s) : s
            while src.count > 1, src.hasSuffix("/") { src.removeLast() }
            guard let root = DirEntry.stat(src) else { p.problems.append(localized("“\(src)” was not found.")); continue }
            if !names.insert(root.name).inserted {
                p.problems.append(localized("Several sources are named “\(root.name)”. Copy them separately."))
            }
            let real = root.kind == .symlink ? src : (src as NSString).resolvingSymlinksInPath
            if root.kind == .directory, p.destination == real || p.destination.hasPrefix(real + "/") {
                p.problems.append(localized("The destination is inside “\(root.name)”.")); continue
            }
            if (real as NSString).deletingLastPathComponent == p.destination {
                p.problems.append(localized("“\(root.name)” is already in the destination folder.")); continue
            }
            let parent = (src as NSString).deletingLastPathComponent, base = parent == "/" ? "" : parent
            let rootExists = add(root, src, base, root.name)
            guard root.kind == .directory else { continue }
            var pending = [(src, root.name, rootExists)]
            while let (dir, rel, folderExists) = pending.popLast() {
                if isCancelled() { return p }
                do {
                    let entries = try reader.list(dir)
                    let siblings = splitsMetadata ? Set(entries.map(\.name)) : []
                    for e in entries {
                        // exFAT and similar volumes store extended attributes in ._ files. macOS merges them when it reads the main file.
                        if e.kind == .file, e.name.hasPrefix("._"), siblings.contains(String(e.name.dropFirst(2))),
                            isAppleDouble(dir + "/" + e.name)
                        {
                            continue
                        }
                        let exists = add(
                            e, dir + "/" + e.name, base, rel + "/" + e.name, mayExist: folderExists,
                            mayHaveMetadata: !splitsMetadata || siblings.contains("._" + e.name))
                        if e.kind == .directory { pending.append((dir + "/" + e.name, rel + "/" + e.name, exists)) }
                    }
                } catch { unreadable += 1 }
            }
        }

        if let t = p.targetVolume {
            if t.readOnly {
                p.problems.append(
                    t.fileSystem == "ntfs"
                        ? localized("“\(t.name)” is read only, because macOS cannot write to NTFS.")
                        : localized("“\(t.name)” is read only."))
            }
            if !p.canClone, p.allocatedBytes > t.available {
                let need = Fmt.bytes(p.allocatedBytes), free = Fmt.bytes(t.available)
                // Many files may be skipped when names match, so only warn then.
                if p.conflicts > 0 {
                    p.warnings.append(localized("The space may not be enough. The copy needs \(need), but only \(free) are available."))
                } else {
                    p.problems.append(localized("Not enough space. The copy needs \(need), but only \(free) are available."))
                }
            }
            if t.fileSystem == "msdos", p.files.contains(where: { $0.size >= 4 << 30 }) {
                p.problems.append(localized("FAT32 does not support files of 4 GB or more."))
            }
            let waste = p.allocatedBytes - p.totalBytes
            if cluster >= 32768, waste > 100_000_000, Double(waste) > Double(p.totalBytes) * 0.1 {
                p.warnings.append(
                    localized("The destination uses clusters of \(cluster / 1024) KB. Small files take up \(Fmt.bytes(waste)) more there."))
            }
        }
        if !canCreateFiles(in: p.destination, network: p.targetVolume?.kind == .network && p.targetVolume?.readOnly == false) {
            p.problems.append(localized("You do not have permission to write to the destination folder."))
        }
        if unreadable > 0 { p.problems.append(localized("\(unreadable) folders cannot be read. Check their permissions.")) }
        if special > 0 { p.warnings.append(localized("\(special) special files, such as pipes and sockets, will not be copied.")) }
        if p.datalessCount > 0 {
            p.warnings.append(
                localized(
                    "\(p.datalessCount) files are still in iCloud. \(Fmt.bytes(p.datalessBytes)) will be downloaded first, at the speed of the network."
                ))
        }
        return p
    }
}
