import AppKit
import DiskeedCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ a: NSApplication, open urls: [URL]) { for u in urls { AppModel.shared.open(u) } }

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.activate()
        UpdateController.shared.start()
        // A launch caused by a URL is not a default launch. The request decides what to show.
        if n.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true { AppModel.shared.openMain?() }
        #if DEBUG
        DebugLaunch.apply()
        #endif
    }

    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        AppModel.shared.openMain?()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool {
        !(UserDefaults.standard.object(forKey: SettingKey.menuBar) as? Bool ?? true) && !AppModel.shared.transfer.isRunning
    }

    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        let m = AppModel.shared
        if m.transfer.isRunning || m.bench.isRunning {
            let alert = NSAlert()
            alert.messageText =
                m.transfer.isRunning
                ? String(localized: "A transfer is still running. Quit anyway?")
                : String(localized: "A benchmark is still running. Quit anyway?")
            alert.informativeText =
                m.transfer.isRunning
                ? String(localized: "Files that are already copied will be kept.") : String(localized: "The test files will be removed.")
            alert.addButton(withTitle: String(localized: "Keep Running")); alert.addButton(withTitle: String(localized: "Quit"))
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
            m.transfer.cancel(); m.bench.cancel()
            // Give the background threads time to remove their temporary files.
            Task { @MainActor in
                for _ in 0..<100 where m.transfer.isRunning || m.bench.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
                m.space.save()
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        m.space.save()
        return .terminateNow
    }
}
