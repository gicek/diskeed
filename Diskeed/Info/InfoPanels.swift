import AppKit
import DiskeedCore
import SwiftUI

/// Manages the info panels, one per selection.
@MainActor
final class InfoPanels: NSObject, NSWindowDelegate {
    static let shared = InfoPanels()
    private var open: [String: NSPanel] = [:]

    func show(_ paths: [String]) {
        let key = paths.joined(separator: "\n")
        if let w = open[key] { w.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        let host = NSHostingController(
            rootView: InfoPanelView(info: InfoModel(paths), close: { [weak self] in self?.open[key]?.close() }).environment(AppModel.shared)
        )
        host.sizingOptions = .preferredContentSize
        // The content extends below the title bar. Otherwise the panel would be taller by the height of the bar.
        host.safeAreaRegions = []
        let w = NSPanel(contentViewController: host)
        w.styleMask = [.titled, .closable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden
        for b in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] { w.standardWindowButton(b)?.isHidden = true }
        w.title = (paths[0] as NSString).lastPathComponent
        w.isMovableByWindowBackground = true; w.isReleasedWhenClosed = false; w.hidesOnDeactivate = false
        w.isOpaque = false; w.backgroundColor = .clear
        w.identifier = NSUserInterfaceItemIdentifier(key); w.delegate = self
        open[key] = w
        place(w)
        NSApp.activate(); w.makeKeyAndOrderFront(nil)
    }

    /// Opens next to the pointer, where the context menu was. The content grows, so leave room below.
    private func place(_ w: NSPanel) {
        let m = NSEvent.mouseLocation
        guard let s = (NSScreen.screens.first { $0.frame.contains(m) } ?? NSScreen.main)?.visibleFrame else { return w.center() }
        let x = min(max(m.x + 12, s.minX + 12), s.maxX - InfoPanelView.width - 12), top = max(min(m.y + 40, s.maxY - 12), s.minY + 640)
        w.setFrameTopLeftPoint(NSPoint(x: x, y: min(top, s.maxY - 12)))
    }
    /// Closes the panels that show items of a volume, which ends their counting.
    func close(on mountPoint: String) {
        for (key, panel) in open
        where key.split(separator: "\n").contains(where: { DataVolume.isInside(String($0), mountPoint: mountPoint) }) {
            panel.close()
        }
    }

    func windowWillClose(_ n: Notification) {
        guard let w = n.object as? NSPanel, let k = w.identifier?.rawValue else { return }
        open[k] = nil; w.contentViewController = nil
    }
}
