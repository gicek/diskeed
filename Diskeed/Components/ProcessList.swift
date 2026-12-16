import DiskeedCore
import SwiftUI

/// A process list of fixed height. Apps appear and disappear in place, so the panel keeps its size.
struct ProcessList: View {
    @Environment(AppModel.self) private var model
    let rows: Int, spacing: CGFloat; var column: CGFloat = 108
    var body: some View {
        let list = Array(model.processes.prefix(rows))
        ProcessRows(list: list, spacing: spacing, column: column)
            .frame(maxWidth: .infinity).frame(height: CGFloat(rows) * ProcessRows.rowHeight + CGFloat(rows - 1) * spacing)
            .overlay {
                if list.isEmpty { Label("No notable disk activity", systemImage: "moon.zzz").font(.callout).foregroundStyle(.secondary) }
            }
            .animation(.smooth(duration: 0.3), value: list.isEmpty)
            .onAppear { model.processLists += 1 }
            .onDisappear { model.processLists -= 1 }
    }
}

/// The rows of the list. They fade in and out and move to their place when the list changes, which happens every few
/// seconds. Core Animation does that with the graphics hardware. An animation of SwiftUI would work out the layout of
/// the whole window again for every frame.
private struct ProcessRows: NSViewRepresentable {
    static let rowHeight: CGFloat = 18
    let list: [ProcessRate], spacing: CGFloat, column: CGFloat

    func makeNSView(context: Context) -> RowsView { RowsView() }
    func updateNSView(_ view: RowsView, context: Context) { view.show(list, spacing: spacing, column: column) }

    final class RowsView: NSView {
        private struct Row { let view: NSHostingView<ProcessRow>; var process: ProcessRate }
        private var rows: [String: Row] = [:]
        private var order: [String] = []
        private var spacing: CGFloat = 0
        /// The first list appears as it is.
        private var isShown = false

        override var isFlipped: Bool { true }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        func show(_ list: [ProcessRate], spacing: CGFloat, column: CGFloat) {
            self.spacing = spacing
            let ids = list.map(\.id), animates = isShown && window != nil && ids != order
            isShown = true
            for id in order where !ids.contains(id) {
                guard let gone = rows.removeValue(forKey: id)?.view else { continue }
                // Fades out where it is, while the others move up.
                guard animates else { gone.removeFromSuperview(); continue }
                animate(gone, "opacity", to: 0)
                gone.alphaValue = 0
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { gone.removeFromSuperview() }
            }
            order = ids
            for (index, process) in list.enumerated() {
                let frame = frame(index)
                if var row = rows[process.id] {
                    if row.process != process {
                        row.process = process; rows[process.id] = row
                        row.view.rootView = ProcessRow(process: process, column: column)
                    }
                    guard row.view.frame != frame else { continue }
                    if animates { animate(row.view, "position", to: frame.origin) }
                    row.view.frame = frame
                } else {
                    let view = NSHostingView(rootView: ProcessRow(process: process, column: column))
                    // The size comes from this view. Otherwise every row would have the window work out its size again.
                    view.sizingOptions = []
                    view.autoresizingMask = [.width]
                    view.frame = frame
                    addSubview(view)
                    rows[process.id] = Row(view: view, process: process)
                    if animates { animate(view, "opacity", from: 0, to: 1) }
                }
            }
        }

        private func frame(_ index: Int) -> NSRect {
            NSRect(x: 0, y: CGFloat(index) * (ProcessRows.rowHeight + spacing), width: bounds.width, height: ProcessRows.rowHeight)
        }

        /// Starts where the row is on screen, which can be in the middle of the last animation. The same curve as
        /// `Animation.smooth(duration: 0.3)`.
        private func animate(_ view: NSView, _ key: String, from: Any? = nil, to: Any) {
            guard let layer = view.layer else { return }
            let animation = CASpringAnimation(perceptualDuration: 0.3, bounce: 0)
            animation.keyPath = key
            animation.fromValue = from ?? (layer.presentation() ?? layer).value(forKeyPath: key)
            animation.toValue = to
            animation.duration = animation.settlingDuration
            layer.add(animation, forKey: key)
        }
    }
}

struct ProcessRow: View {
    let process: ProcessRate; var column: CGFloat = 108
    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: icon).resizable().frame(width: 18, height: 18)
            Text(name).font(.callout).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            RateLine(rate: DiskRate(read: process.read, write: process.write), column: column)
        }
        .help(process.path)
    }
    private var name: String { process.appPath.map(FileIcons.appName) ?? process.name }
    private var icon: NSImage { FileIcons.icon(process.appPath ?? (process.path.isEmpty ? "/bin/ls" : process.path), side: 18) }
}
