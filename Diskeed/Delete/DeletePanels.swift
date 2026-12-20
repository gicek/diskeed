import AppKit
import DiskeedCore
import OSLog
import SwiftUI

/// Deletes items for good, each selection in a panel of its own: it counts the items, asks, then shows the progress.
@MainActor
final class DeletePanels: NSObject, NSWindowDelegate {
    static let shared = DeletePanels()
    private var open: [String: (panel: NSPanel, model: DeleteModel)] = [:]

    func start(_ paths: [String]) {
        Task { await present(paths) }
    }

    func present(_ selection: [String]) async {
        let paths = await Task.detached { selection.map { ($0 as NSString).standardizingPath } }.value
        guard let first = paths.first, await permits(paths) else { return }
        let key = paths.joined(separator: "\n")
        if let o = open[key] { o.panel.makeKeyAndOrderFront(nil); NSApp.activate(); return }

        let model = DeleteModel(paths)
        let host = NSHostingController(rootView: DeleteView(model: model, close: { [weak self] in self?.open[key]?.panel.close() }))
        host.sizingOptions = .preferredContentSize
        host.safeAreaRegions = []
        let w = NSPanel(contentViewController: host)
        w.styleMask = [.titled, .closable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden
        for b in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] { w.standardWindowButton(b)?.isHidden = true }
        w.title = (first as NSString).lastPathComponent
        w.isMovableByWindowBackground = true; w.isReleasedWhenClosed = false; w.hidesOnDeactivate = false
        w.identifier = NSUserInterfaceItemIdentifier(key); w.delegate = self
        open[key] = (w, model)
        w.center()
        NSApp.activate(); w.makeKeyAndOrderFront(nil)
        model.count()
    }

    var models: [DeleteModel] { open.values.map(\.model) }

    /// Both deletion commands recheck the selection after confirmation. A network mount may answer slowly.
    func permits(_ paths: [String]) async -> Bool {
        while true {
            let busy = AppModel.shared.busyPaths
            let result = await Task.detached { () -> (String, String?)? in
                for path in paths {
                    if let reason = Deleter.refusal(path) { return (path, reason) }
                    if Deleter.overlaps(path, busy) { return (path, nil) }
                }
                return nil
            }.value
            if let (p, reason) = result {
                refuse(
                    String(localized: "“\((p as NSString).lastPathComponent)” cannot be deleted"),
                    reason ?? String(localized: "A copy or a verification in progress uses it. Wait until it is finished."))
                return false
            }
            if busy == AppModel.shared.busyPaths { return true }
        }
    }

    private func refuse(_ title: String, _ reason: String) {
        let a = NSAlert()
        a.messageText = title; a.informativeText = reason
        NSApp.activate(); a.runModal()
    }

    /// Stops the deletions on a volume, which is about to be ejected.
    func cancel(on mountPoint: String) {
        for (_, o) in open where o.model.paths.contains(where: { DataVolume.isInside($0, mountPoint: mountPoint) }) { o.model.cancel() }
    }

    /// Closing the panel stops the deletion. What is deleted by then stays deleted.
    func windowWillClose(_ n: Notification) {
        guard let w = n.object as? NSPanel, let k = w.identifier?.rawValue else { return }
        open[k]?.model.cancel()
        open[k] = nil; w.contentViewController = nil
    }
}

@MainActor @Observable
final class DeleteModel {
    let paths: [String]
    private(set) var status = Deleter.Status()
    @ObservationIgnored private let deleter: Deleter
    @ObservationIgnored private var task: Task<Void, Never>?
    private static let log = Logger(subsystem: "com.gicek.diskeed", category: "delete")

    init(_ paths: [String]) {
        self.paths = paths
        deleter = Deleter(paths: paths)
    }

    var title: String {
        let name = (paths[0] as NSString).lastPathComponent
        return paths.count > 1 ? String(localized: "“\(name)” and \(paths.count - 1) more items") : String(localized: "“\(name)”")
    }

    func count() { work { $0.prepare() } }

    private var confirming = false
    func delete() {
        guard !confirming, status.phase == .ready else { return }
        confirming = true
        Task {
            guard await DeletePanels.shared.permits(paths) else { confirming = false; return }
            // A copy may have started while the panel was open.
            Self.log.info("Deleting \(self.status.itemsTotal) items")
            work { _ = $0.run() }
        }
    }

    func cancel() { deleter.cancel() }

    /// Runs a step of the deleter in the background and follows its status meanwhile.
    private func work(_ step: @escaping @Sendable (Deleter) -> Void) {
        let d = deleter
        Thread.detachNewThread {
            step(d)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.status = d.status; self.ended()
                }
            }
        }
        task?.cancel()
        task = follow { [weak self] in
            guard let self else { return false }
            self.status = d.status
            return self.status.isActive
        }
    }

    private func ended() {
        guard status.phase == .finished || status.phase == .cancelled else { return }
        Self.log.info("Deleted \(self.status.itemsDone) of \(self.status.itemsTotal) items, \(self.status.failureCount) failed")
        AppModel.shared.space.deleted(paths)
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }
}

struct DeleteView: View {
    static let width: CGFloat = 420
    let model: DeleteModel, close: () -> Void

    var body: some View {
        let s = model.status
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: symbol(s)).font(.system(size: 34)).foregroundStyle(color(s)).frame(width: 44).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(heading(s)).font(.title3.weight(.semibold)).lineLimit(2).truncationMode(.middle)
                    Text(detail(s)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if s.phase != .ready {
                VStack(alignment: .leading, spacing: 6) {
                    Meter(fraction: s.phase == .counting ? 0 : s.fraction, color: color(s), height: 8)
                    Text(progress(s)).font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
            }
            if !s.failures.isEmpty, !s.isActive {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(s.failures.enumerated()), id: \.offset) {
                            Text($0.element).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
            }
            HStack {
                Spacer()
                switch s.phase {
                case .ready:
                    Button("Cancel", role: .cancel) { close() }.keyboardShortcut(.cancelAction)
                    Button("Delete Immediately", role: .destructive) { model.delete() }
                case .counting, .deleting:
                    Button("Stop", role: .cancel) { model.cancel() }.keyboardShortcut(.cancelAction)
                case .finished, .cancelled:
                    Button("Done") { close() }.keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
        }
        .padding(.horizontal, 22).padding(.top, 30).padding(.bottom, 20)
        .frame(width: Self.width)
    }

    private func heading(_ s: Deleter.Status) -> String {
        switch s.phase {
        case .counting, .ready: String(localized: "Delete \(model.title) immediately?")
        case .deleting: String(localized: "Deleting \(model.title)")
        case .finished: s.failureCount > 0 ? String(localized: "Some items were not deleted") : String(localized: "Deleted \(model.title)")
        case .cancelled: String(localized: "Deletion stopped")
        }
    }

    private func detail(_ s: Deleter.Status) -> String {
        switch s.phase {
        case .counting: String(localized: "Counting the items…")
        case .ready, .deleting:
            Fmt.list([String(localized: "\(s.itemsTotal) items"), String(localized: "\(Fmt.bytes(s.bytesTotal)) on disk")]) + "\n"
                + String(localized: "The items do not go to the Trash and cannot be restored.")
        case .finished:
            s.failureCount > 0
                ? String(localized: "\(s.failureCount) items could not be deleted. Everything else is gone.")
                : String(localized: "\(Fmt.bytes(s.bytesDone)) are available again.")
        case .cancelled: String(localized: "The items that were deleted by then cannot be restored. The rest is still there.")
        }
    }

    private func progress(_ s: Deleter.Status) -> String {
        guard s.phase != .counting else { return " " }
        return Fmt.list([
            String(localized: "\(s.itemsDone) of \(s.itemsTotal) items"),
            String(localized: "\(Fmt.bytes(s.bytesDone)) freed"),
        ])
    }

    private func symbol(_ s: Deleter.Status) -> String {
        switch s.phase {
        case .finished: s.failureCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
        case .cancelled: "slash.circle"
        default: "trash.fill"
        }
    }
    private func color(_ s: Deleter.Status) -> Color {
        switch s.phase {
        case .finished: s.failureCount > 0 ? .orange : .green
        case .cancelled: .secondary
        default: .red
        }
    }
}
