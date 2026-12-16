import AppKit
import DiskeedCore
import Observation

/// Compares originals with their copies, checks files against a list of checksums, or creates such a list.
@MainActor @Observable
final class VerifyModel {
    enum Mode: Equatable {
        case compare, check
        /// Creates the list and saves it here.
        case save(URL)
    }

    var originals: [URL] = []
    /// The folder that holds the copies, or the files of a list.
    var folder: URL?
    private(set) var mode = Mode.compare
    /// Views hear of progress only while a window is on screen, and of a start and an end at once. `Screen` has the reason.
    private(set) var status: VerifyStatus? {
        get { access(keyPath: \.status); return measuredStatus }
        set {
            if Screen.isOn || newValue?.phase != measuredStatus?.phase {
                withMutation(keyPath: \.status) { measuredStatus = newValue }
            } else {
                measuredStatus = newValue; isStale = true
            }
        }
    }
    @ObservationIgnored private var measuredStatus: VerifyStatus?
    @ObservationIgnored private var isStale = false
    /// Why the list could not be saved.
    private(set) var saveError: String?
    /// Whether the result has checksums that can be saved.
    private(set) var hasChecksums = false
    @ObservationIgnored private var verifier: Verifier?

    var isRunning: Bool { status?.isActive == true }

    /// A single file that ends in .sha256 is a list of checksums, and the other side is the folder of its files.
    var list: URL? {
        originals.count == 1 && originals[0].pathExtension.lowercased() == ChecksumManifest.fileExtension ? originals[0] : nil
    }
    var canStart: Bool { !originals.isEmpty && folder != nil && !isRunning }

    func pickOriginals() { add(FolderPanel.originals()) }
    func pickFolder() { if let f = FolderPanel.copies() { folder = f } }
    func add(_ urls: [URL]) {
        guard !isRunning else { return }
        if status != nil { reset() }
        for u in urls where u.isFileURL && !originals.contains(u) { originals.append(u) }
    }
    func remove(_ u: URL) { originals.removeAll { $0 == u } }

    func start() {
        guard canStart, let folder else { return }
        if let list {
            run(.check(manifest: list.path, folder: folder.path), .check)
        } else {
            run(.compare(Verifier.Pair.pairs(originals.map(\.path), in: folder.path)), .compare)
        }
    }

    /// Asks where to save first, so that the list is written as soon as it is complete.
    func createChecksums() {
        guard !originals.isEmpty, list == nil, !isRunning, let url = askWhereToSave() else { return }
        run(.digest(originals.map(\.path)), .save(url))
    }

    /// Saves the checksums of the originals of the comparison on screen.
    func saveChecksums() {
        guard !isRunning, let list = verifier?.manifest, let url = askWhereToSave() else { return }
        write(list, to: url)
    }

    private func askWhereToSave() -> URL? {
        guard let first = originals.first else { return nil }
        return FolderPanel.checksums(name: first.deletingPathExtension().lastPathComponent, in: first.deletingLastPathComponent())
    }

    private func write(_ list: ChecksumManifest, to url: URL) {
        do {
            // Written to a temporary file first and renamed when complete.
            try list.text.write(to: url, atomically: true, encoding: .utf8)
            saveError = nil
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func run(_ job: Verifier.Job, _ mode: Mode) {
        let v = Verifier(job)
        verifier = v; self.mode = mode; saveError = nil; hasChecksums = false
        status = VerifyStatus()
        Thread.detachNewThread { v.run() }
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, self.verifier === v else { return }
                self.status = v.status
                if !self.isRunning { self.finished(v); return }
            }
        }
    }

    private func finished(_ v: Verifier) {
        if case .save(let url) = mode, let list = v.manifest { write(list, to: url) }
        hasChecksums = mode == .compare && !(v.manifest?.entries.isEmpty ?? true)
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    func cameOnScreen() {
        guard isStale else { return }
        isStale = false
        withMutation(keyPath: \.status) {}
    }

    func cancel() { verifier?.cancel() }
    func reset() {
        guard !isRunning else { return }
        verifier = nil; status = nil; originals = []; folder = nil; saveError = nil; hasChecksums = false; mode = .compare
    }
}
