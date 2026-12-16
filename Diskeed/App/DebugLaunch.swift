#if DEBUG
import AppKit
import DiskeedCore
import SwiftUI

/// Opens a given state from launch arguments, for checking the interface in debug builds.
///
/// | Argument | Effect |
/// |---|---|
/// | `-debugDark YES` | Dark appearance |
/// | `-debugWidth <points>` | Width of the main window |
/// | `-debugPage <page>` | Opens a page, such as `ports` or `volume:/` |
/// | `-debugPanels YES` | Shows the menu bar panel and the settings as windows |
/// | `-debugAtLogin YES` | Launches as the system does at login |
/// | `-debugOpensOnLaunch YES` | Lets the system open the main window on launch, as macOS 14 does |
/// | `-debugSettings <pane>` | Opens the Settings window with a pane, such as `about` |
/// | `-debugSpace <folder>` | Scans a folder, with `-debugFiles YES` for the largest files |
/// | `-debugFrom <path> -debugTo <folder>` | Prepares a transfer, with `-debugStart YES` to run it |
/// | `-debugBench YES` | Benchmarks the first external disk |
/// | `-debugVerify <original> -debugTo <folder>` | Compares an item with its copy in a folder, or checks a list of checksums |
/// | `-debugEject <volume>` | Ejects a volume, such as a disk image, as the Eject button does |
/// | `-debugNotice YES` | Sends the notification of a disk that dropped to USB 2.0, for the first disk |
@MainActor
enum DebugLaunch {
    private static let arguments = UserDefaults.standard

    static func apply() {
        if arguments.bool(forKey: "debugDark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        Task {
            // Wait for the window and the list of disks.
            try? await Task.sleep(for: .seconds(1.5))
            await open(AppModel.shared)
        }
    }

    private static func open(_ model: AppModel) async {
        let width = arguments.integer(forKey: "debugWidth")
        if width > 0 { NSApp.windows.first { $0.frame.height > 300 }?.setContentSize(NSSize(width: width, height: 640)) }
        if let page = arguments.string(forKey: "debugPage") { model.page = AppPage(stored: page) }
        if arguments.bool(forKey: "debugPanels") {
            show(MenuBarPanel().environment(model), at: 200)
            show(SettingsView(), at: 600)
        }
        // The real Settings window, since its title bar differs from that of a plain window.
        if let pane = arguments.string(forKey: "debugSettings") {
            SettingsView.initialPane = SettingsPane(rawValue: pane) ?? .general
            model.openSettings?()
        }
        if let folder = arguments.string(forKey: "debugSpace") {
            model.page = .section(.space)
            model.space.open(folder)
            if arguments.bool(forKey: "debugFiles") {
                await wait { model.space.isScanning }
                model.space.mode = .files
            }
        }
        if let original = arguments.string(forKey: "debugVerify") {
            model.showTransfer(.verify)
            model.verify.add([URL(fileURLWithPath: original)])
            if let to = arguments.string(forKey: "debugTo") {
                model.verify.folder = URL(fileURLWithPath: to)
                if arguments.bool(forKey: "debugStart") { model.verify.start() }
            }
            return
        }
        if let path = arguments.string(forKey: "debugEject"), let disk = model.volumes.first(where: { $0.path == path }) {
            model.eject(disk)
        }
        if arguments.bool(forKey: "debugNotice"), let disk = model.volumes.first {
            ConnectionNotifier.shared.post(
                .init(
                    key: "debug", volumeID: disk.id, volumeName: disk.name, title: "The disk dropped to USB 2.0",
                    detail:
                        "The disk reports support for a faster USB version but runs at 480 Mbps. Try another cable that supports USB 3, or another port."
                ))
        }
        if let from = arguments.string(forKey: "debugFrom"), let to = arguments.string(forKey: "debugTo") {
            model.showTransfer(.own)
            model.transfer.destination = URL(fileURLWithPath: to)
            model.transfer.add([URL(fileURLWithPath: from)])
            await wait { model.transfer.isPlanning }
            if arguments.bool(forKey: "debugStart") { model.transfer.start() }
        }
        if arguments.bool(forKey: "debugBench"), let disk = model.volumes.first(where: { $0.kind == .external }) {
            model.benchmark(disk)
            model.bench.start(disk)
        }
    }

    private static func show(_ view: some View, at x: CGFloat) {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: x, y: 300))
        window.orderFront(nil)
    }

    private static func wait(while condition: () -> Bool) async {
        while condition() { try? await Task.sleep(for: .milliseconds(100)) }
    }
}
#endif
