import AppKit
import DiskeedCore
import Observation
import SwiftUI

@MainActor @Observable
final class SpaceModel {
    enum Mode: String { case folders, files }
    private(set) var root: String?
    private(set) var path = ""
    private(set) var items: [SpaceItem] = []
    /// The mode that `items` belongs to. It changes once the data is ready, so old content never flashes up.
    private(set) var shownMode = Mode.folders
    var listKey: String { shownMode.rawValue + path }
    /// The second and third level of the treemap.
    private(set) var nested: [String: [SpaceItem]] = [:]
    private(set) var total: SpaceItem?
    /// Folder colors, assigned when a folder is opened and kept during live updates.
    private(set) var hues: [String: Int] = [:]
    @ObservationIgnored private var huesFor = ""
    /// Always current. Views hear of it only while a window is on screen. `Screen` has the reason.
    private(set) var progress: SpaceProgress {
        get { liveProgress.value }
        set { liveProgress.set(newValue) }
    }
    private let liveProgress = OnScreenValue(SpaceProgress())
    private(set) var isScanning = false
    private(set) var isReady = false
    private(set) var updated: Date?
    private(set) var error: String?
    var mode = Mode.folders { didSet { reload() } }

    @ObservationIgnored private var scanner: SpaceScanner?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var reloadToken = 0
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var isVisible = false
    /// The index is being loaded again. Until then, the page keeps its content.
    @ObservationIgnored private var isResuming = false
    @ObservationIgnored private var unloading: Task<Void, Never>?

    func open(_ target: String, rescan: Bool = false) {
        retire()
        generation += 1; isResuming = false
        let g = generation
        items = []; nested = [:]; total = nil; isReady = false; error = nil; progress = SpaceProgress()
        root = target; path = target; isScanning = true
        // Looking at the folder can take long on a volume that does not answer, so the main thread does not do it.
        Thread.detachNewThread {
            let s = SpaceScanner(root: target)
            DispatchQueue.main.async { MainActor.assumeIsolated { if self.generation == g { self.begin(s, target, g, rescan: rescan) } } }
        }
    }

    private func begin(_ s: SpaceScanner?, _ target: String, _ g: Int, rescan: Bool) {
        guard let s else {
            root = nil; error = String(localized: "“\(target)” could not be opened."); isScanning = false; return
        }
        scanner = s; root = s.root; path = s.root
        observe(s, g)
        Thread.detachNewThread {
            let loaded = !rescan && s.load()
            let ok = loaded || s.scan()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.generation == g else { return }
                    self.poll?.cancel()
                    self.isScanning = false; self.isReady = ok; self.progress = s.progress
                    self.updated = Date(); self.reload()
                    if !self.isVisible { self.disappeared() }
                }
            }
            if ok, !loaded { s.save() }
        }
        poll = follow { [weak self] in
            guard let self, self.generation == g, self.isScanning else { return false }
            self.progress = s.progress
            return true
        }
    }

    private func observe(_ s: SpaceScanner, _ g: Int) {
        s.onChange = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { if self?.generation == g { self?.updated = Date(); self?.reload() } } }
        }
    }

    // MARK: Memory

    func appeared() {
        isVisible = true
        unloading?.cancel()
        resume()
    }

    /// The index of a whole disk takes up much memory, so it is unloaded when the page stays closed.
    func disappeared() {
        isVisible = false
        unloading?.cancel()
        unloading = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { self?.unload() }
        }
    }

    /// Keeps the index if it cannot be saved, since another scan would take much longer.
    private func unload() {
        guard let s = scanner, isReady, !isResuming else { return }
        let g = generation
        DispatchQueue.global(qos: .utility).async {
            let saved = s.save()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.generation == g, !self.isVisible else { return }
                    // Not saved while the index catches up with past changes. Try again later.
                    guard saved else { self.disappeared(); return }
                    // A change after the save is in the event history and follows when the index is loaded.
                    s.stopWatching()
                    self.scanner = nil
                }
            }
        }
    }

    private func resume() {
        guard scanner == nil, isReady, !isResuming, let root else { return }
        generation += 1
        let g = generation
        isResuming = true
        Thread.detachNewThread {
            let s = SpaceScanner(root: root), ok = s?.load() ?? false
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.generation == g else { s?.stopWatching(); return }
                    self.isResuming = false
                    guard let s, ok else { self.open(root); return }
                    self.scanner = s
                    self.observe(s, g)
                    self.updated = Date(); self.reload()
                    if !self.isVisible { self.disappeared() }
                }
            }
        }
    }

    /// Before the scan began, there is nothing to keep, so the page closes.
    func stop() { if let scanner { scanner.cancel() } else if isScanning { close() } }
    func close() { retire(); generation += 1; isResuming = false; scanner = nil; root = nil; isScanning = false; isReady = false }
    /// Blocks, so use it only when the app quits.
    func save() { if isReady { scanner?.save() } }
    /// Ends all reading, which would keep a disk from being ejected, and saves the index in the background.
    private func retire() {
        poll?.cancel()
        guard let s = scanner else { return }
        s.stopWatching(); s.cancel()
        if isReady { DispatchQueue.global(qos: .utility).async { s.save() } }
    }
    func navigate(_ p: String) {
        guard isReady else { return }
        path = p
        // Changing the mode reloads by itself.
        if mode == .folders { reload() } else { mode = .folders }
    }

    var breadcrumbs: [(name: String, path: String)] {
        guard let root else { return [] }
        var out = [(rootName, root)]
        guard path.hasPrefix(root), path != root else { return out }
        var p = root
        for c in path.dropFirst(root.count).split(separator: "/") { p += (p == "/" ? "" : "/") + c; out.append((String(c), p)) }
        return out
    }
    var rootName: String {
        guard let root else { return "" }
        return AppModel.shared.volumes.first { $0.scanRoot == root }?.name ?? (root as NSString).lastPathComponent
    }

    private func reload() {
        guard let s = scanner, isReady, !isResuming else { return }
        reloadToken += 1
        let t = reloadToken, p = path, m = mode
        DispatchQueue.global(qos: .userInitiated).async {
            // The current folder may have been deleted. Go up to the closest one that still exists.
            var dir = p
            while s.summary(dir) == nil, dir.count > s.root.count { dir = (dir as NSString).deletingLastPathComponent }
            let list = m == .files ? s.largestFiles(under: dir) : s.contents(dir)
            var sub: [String: [SpaceItem]] = [:]
            if m == .folders {
                for i in list.prefix(24) where i.isDirectory {
                    let second = Array(s.subdirectories(i.path).prefix(20))
                    sub[i.path] = second
                    for j in second.prefix(10) { sub[j.path] = Array(s.subdirectories(j.path).prefix(14)) }
                }
            }
            let sum = s.summary(dir), prog = s.progress
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.reloadToken == t else { return }
                    if self.huesFor != dir { self.hues = [:]; self.huesFor = dir }
                    if m == .folders {
                        for i in list where i.isDirectory && i.allocated > 0 && self.hues[i.path] == nil {
                            guard self.hues.count < Color.categorical.count else { break }
                            self.hues[i.path] = self.hues.count
                        }
                    }
                    self.shownMode = m
                    self.path = dir; self.items = list; self.nested = sub; self.total = sum; self.progress = prog
                }
            }
        }
    }

    /// Shows at once that items were deleted. macOS reports most deletions by itself, but not all of them.
    func deleted(_ paths: [String]) {
        guard let s = scanner else { return }
        let folders = Array(Set(paths.map { ($0 as NSString).deletingLastPathComponent }))
        DispatchQueue.global(qos: .userInitiated).async { s.reread(folders) }
    }

    func reveal(_ i: SpaceItem) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: DataVolume.display(i.path))])
    }

    func trash(_ i: SpaceItem) {
        Task { await confirmTrash(i) }
    }

    private func confirmTrash(_ i: SpaceItem) async {
        let path = DataVolume.display(i.path)
        guard await DeletePanels.shared.permits([path]) else { return }
        let selection: Deleter.Identity
        do { selection = try await Task.detached { try Deleter.Identity(path: path) }.value } catch {
            NSAlert(error: error).runModal(); return
        }
        let a = NSAlert()
        a.messageText = String(localized: "Move “\(i.name)” to the Trash?")
        var info = [Fmt.bytes(i.allocated)]
        if i.isDirectory { info.append(String(localized: "\(i.files) files")) }
        a.informativeText = Fmt.list(info) + "\n" + String(localized: "The space becomes available once you empty the Trash.")
        a.addButton(withTitle: String(localized: "Move to Trash")); a.addButton(withTitle: String(localized: "Cancel"))
        a.buttons[0].hasDestructiveAction = true
        guard a.runModal() == .alertFirstButtonReturn else { return }
        guard await DeletePanels.shared.permits([path]) else { return }
        let access: PathAccess
        do {
            access = try await Task.detached {
                let claim = try PathAccess.acquire([path], deleting: true)
                try selection.check(path)
                return claim
            }.value
        } catch { NSAlert(error: error).runModal(); return }
        NSWorkspace.shared.recycle([URL(fileURLWithPath: path, isDirectory: i.isDirectory)]) { @Sendable _, e in
            access.release()
            guard let e else { return }
            DispatchQueue.main.async { NSAlert(error: e).runModal() }
        }
    }
}
