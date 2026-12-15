import AppKit
import DiskeedCore
import Observation

@MainActor @Observable
final class InfoModel {
    let paths: [String]
    let title: String, subtitle: String, icon: NSImage
    let created: Date?, modified: Date?
    /// The folder that the Space page can open, if the selection is one folder.
    let folder: String?
    private(set) var summary = FolderSummary()
    @ObservationIgnored private let job: FolderInfo

    init(_ paths: [String]) {
        self.paths = paths
        job = FolderInfo(paths: paths)
        let u = URL(fileURLWithPath: paths[0])
        let v =
            paths.count == 1
            ? try? u.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .localizedNameKey, .isDirectoryKey]) : nil
        title = paths.count == 1 ? v?.localizedName ?? u.lastPathComponent : String(localized: "\(paths.count) items")
        subtitle = (u.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        icon = paths.count == 1 ? NSWorkspace.shared.icon(forFile: paths[0]) : NSWorkspace.shared.icon(forFiles: paths) ?? NSImage()
        created = v?.creationDate; modified = v?.contentModificationDate
        folder = v?.isDirectory == true ? paths[0] : nil
        let j = job
        Thread.detachNewThread { j.run() }
        Task { [weak self] in
            while let self {
                self.summary = j.summary
                if self.summary.finished { return }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
    deinit { job.cancel() }
}
