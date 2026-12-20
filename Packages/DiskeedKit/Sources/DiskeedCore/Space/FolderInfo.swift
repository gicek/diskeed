import Foundation

/// Totals for the info panel and the storage bar. Lighter than the space index, and grouped by kind.
public struct FolderSummary: Sendable {
    public enum Kind: Int, CaseIterable, Sendable {
        case image, video, audio, document, archive, code, app, system, sidecar, trash, other
        public var title: String {
            switch self {
            case .image: localized("Images")
            case .video: localized("Video")
            case .audio: localized("Audio")
            case .document: localized("Documents")
            case .archive: localized("Archives")
            case .code: localized("Developer Files")
            case .app: localized("Applications")
            case .system: localized("System and Library")
            case .sidecar: localized("macOS Metadata")
            case .trash: localized("Trash")
            case .other: localized("Other")
            }
        }

        private static let table: [String: Kind] = {
            var t: [String: Kind] = [:]
            func add(_ k: Kind, _ s: String) { for e in s.split(separator: " ") { t[String(e)] = k } }
            add(
                .image,
                "jpg jpeg png heic heif gif tif tiff bmp webp avif svg psd psb ai raw dng cr2 cr3 nef arw raf orf rw2 icns ico sketch xcf")
            add(.video, "mp4 mov m4v mkv avi wmv flv webm mts m2ts mpg mpeg 3gp insv braw r3d mxf vob")
            add(.audio, "mp3 m4a aac wav aif aiff flac ogg opus wma caf mid midi amr ape")
            add(.document, "pdf doc docx xls xlsx ppt pptx pages numbers key txt md rtf csv epub mobi azw3 odt ods odp tex log")
            add(.archive, "zip rar 7z tar gz tgz bz2 xz zst dmg iso pkg sparseimage sparsebundle img vmdk vdi qcow2 ipa apk jar")
            add(
                .code,
                "swift c h m mm cpp cc hpp rs go py rb js jsx tsx mjs cjs java kt cs php html css scss less vue json yaml yml toml xml plist sh sql map wasm o a so dylib rlib rmeta class pyc node strings nib car lock d ts pyi pcm swiftmodule dia pack idx jsonl"
            )
            return t
        }()
        static func of(_ name: String, size: Int64 = 0) -> Kind {
            // .ts is used for both TypeScript and video, so the size decides.
            if size > 8_000_000, name.hasSuffix(".ts") { return .video }
            guard let dot = name.utf8.lastIndex(of: UInt8(ascii: ".")), dot > name.startIndex,
                name.utf8.distance(from: dot, to: name.endIndex) <= 13
            else { return .other }
            return table[name[name.index(after: dot)...].lowercased()] ?? .other
        }
    }
    public struct Child: Identifiable, Sendable, Hashable {
        public let path: String
        public let isDirectory: Bool
        public internal(set) var allocated: Int64 = 0
        public var id: String { path }
        public var name: String { (path as NSString).lastPathComponent }
    }
    public internal(set) var logical: Int64 = 0, allocated: Int64 = 0
    public internal(set) var files = 0, folders = 0, denied = 0
    public internal(set) var histogram = SizeHistogram()
    public internal(set) var kinds = [Int64](repeating: 0, count: Kind.allCases.count)
    /// The share of unknown types from which the types say nothing.
    static let unknownShare = 0.95
    /// Whether the types are worth showing: more than one file, and not almost all of an unknown type.
    public var showsKinds: Bool {
        files > 1 && allocated > 0 && Double(kinds[Kind.other.rawValue]) < Double(allocated) * Self.unknownShare
    }
    public internal(set) var children: [Child] = []
    public internal(set) var seconds = 0.0
    public internal(set) var finished = false
    public init() {}
    public var largest: [Child] { Array(children.sorted { ($0.allocated, $1.path) > ($1.allocated, $0.path) }.prefix(5)) }
}

public final class FolderInfo: @unchecked Sendable {
    /// A directory with the index of its top-level item, its device and its inherited kind.
    private struct Job {
        let path: String
        let child: Int?
        let device: Int32
        let kind: FolderSummary.Kind?
    }

    private struct FileKey: Hashable { let device: Int32, id: UInt64 }

    /// Guards everything that changes during a run.
    private let lock = NSLock()
    private var sum = FolderSummary()
    private var began = 0.0
    private var links = Set<FileKey>()
    private let walk = DirectoryWalk<Job>()
    private let paths: [String]
    private let volume: Bool

    /// Replaces the startup disk with its data volume, so that the read-only system part does not count twice.
    /// volume: count a whole disk, with apps and system folders grouped by location instead of file extension.
    public init(paths: [String], volume: Bool = false) {
        self.volume = volume
        self.paths = paths.map(DataVolume.scanRoot)
    }

    public func cancel() { walk.cancel() }

    public var summary: FolderSummary {
        lock.withLock {
            var s = sum
            if !s.finished, began > 0 { s.seconds = now() - began }
            return s
        }
    }

    /// Blocks until done. Lists the content of a single folder, or the items of a selection.
    public func run(threads: Int = 8, background: Bool = false) {
        disableMaterializationOnThisThread()
        let jobs = lock.withLock {
            began = now()
            return paths.compactMap(start)
        }
        let finished = walk.run(jobs, threads: threads, background: background) { [self] job, reader in
            var list = try? reader.list(job.path)
            // Another volume is mounted here. Its entry in the parent folder looks like a folder of this volume.
            if list != nil, reader.device != job.device { list = [] }
            return lock.withLock {
                guard let list else {
                    sum.denied += 1
                    return []
                }
                return take(list, job)
            }
        }
        lock.withLock {
            sum.seconds = now() - began
            sum.finished = finished
        }
    }

    /// Adds a top-level item. Returns the directory to visit, if it is one. The caller holds the lock.
    private func start(_ path: String) -> Job? {
        guard let e = DirEntry.stat(path) else {
            sum.denied += 1
            return nil
        }
        if e.kind == .directory, paths.count == 1 { return Job(path: path, child: nil, device: e.device, kind: nil) }
        sum.children.append(.init(path: path, isDirectory: e.kind == .directory))
        let child = sum.children.count - 1
        guard e.kind == .directory else {
            count(e, child)
            return nil
        }
        sum.folders += 1
        return Job(path: path, child: child, device: e.device, kind: nil)
    }

    /// Adds the entries of a directory and returns its subdirectories. The caller holds the lock.
    private func take(_ list: [DirEntry], _ job: Job) -> [Job] {
        let base = job.path == "/" ? "/" : job.path + "/"
        // macOS creates ._ files on exFAT and similar volumes. They take up space but are not files of the user.
        let siblings = list.contains { $0.name.hasPrefix("._") } ? Set(list.map(\.name)) : []
        var more: [Job] = []
        for e in list {
            if e.kind == .file, e.name.hasPrefix("._"), siblings.contains(String(e.name.dropFirst(2))) {
                sum.allocated += e.allocated
                sum.kinds[FolderSummary.Kind.sidecar.rawValue] += e.allocated
                if let child = job.child { sum.children[child].allocated += e.allocated }
                continue
            }
            let path = base + e.name
            if job.child == nil { sum.children.append(.init(path: path, isDirectory: e.kind == .directory)) }
            let child = job.child ?? sum.children.count - 1
            guard e.kind == .directory else {
                count(e, child, job.kind)
                continue
            }
            sum.folders += 1
            // Do not enter other volumes mounted here.
            guard e.device == job.device else { continue }
            let kind = job.kind ?? (volume ? Self.kind(path) : nil)
            guard kind == .system else {
                more.append(Job(path: path, child: child, device: e.device, kind: kind))
                continue
            }
            // The system share follows from the used space minus everything counted. Skipping these folders avoids reading them
            // and prompting for access. Only the developer folder of a user library is counted.
            let developer = path + "/Developer"
            if path.hasSuffix("/Library"), path.hasPrefix(DataVolume.path + "/Users/"), DirEntry.stat(developer)?.kind == .directory {
                more.append(Job(path: developer, child: child, device: e.device, kind: .code))
            }
        }
        return more
    }

    private static let systemFolders: Set<String> = [
        ".Spotlight-V100", ".fseventsd", ".DocumentRevisions-V100", ".TemporaryItems", ".PKInstallSandboxManager",
        "System Volume Information",
    ]
    private static let developerFolders: Set<String> = ["node_modules", "DerivedData", "Pods", "site-packages", "__pycache__"]
    /// The kind of a folder by its location. With nil, the file extension decides.
    static func kind(_ path: String) -> FolderSummary.Kind? {
        let name = path[path.index(after: path.lastIndex(of: "/") ?? path.startIndex)...]
        if name.hasSuffix(".app") { return .app }
        if name == ".Trash" || name == ".Trashes" || name == "$RECYCLE.BIN" { return .trash }
        if systemFolders.contains(String(name)) { return .system }
        if path.hasPrefix(DataVolume.path + "/") {
            let p = path.dropFirst(DataVolume.path.count + 1).split(separator: "/")
            if p.count == 1 { return p[0] == "Applications" ? .app : p[0] == "Users" ? nil : .system }
            if p.count == 3, p[0] == "Users" {
                if p[2] == "Library" { return .system }
                if p[2] == "Applications" { return .app }
                if p[2] == "Developer" { return .code }
            }
        }
        // Hidden folders almost always hold data and caches of developer tools.
        return name.hasPrefix(".") || developerFolders.contains(String(name)) ? .code : nil
    }
    private func count(_ e: DirEntry, _ child: Int, _ kind: FolderSummary.Kind? = nil) {
        sum.files += 1
        if e.links > 1, !links.insert(FileKey(device: e.device, id: e.fileID)).inserted { return }
        sum.logical += e.logical; sum.allocated += e.allocated
        sum.children[child].allocated += e.allocated
        sum.kinds[(kind ?? .of(e.name, size: e.logical)).rawValue] += e.allocated
        if e.kind == .file { sum.histogram.add(e.logical) }
    }
}
