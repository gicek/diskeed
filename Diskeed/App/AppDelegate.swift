import AppKit
import DiskeedCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ a: NSApplication, open urls: [URL]) {
        // A request that starts the app arrives before the launch is finished.
        if !finishedLaunching { launchedByRequest = true }
        for u in urls { AppModel.shared.open(u) }
    }

    /// Whether a request started the app, and whether the system did at login. `launchIsDefaultUserInfoKey` does not
    /// tell: it is also false when the app starts again after it was forced to quit, and the app would then start
    /// without a window.
    private var launchedByRequest = false, launchedAtLogin = false, finishedLaunching = false

    /// Only the event that launched the app tells that the system started it as a login item.
    private func noteLaunchEvent() {
        let event = NSAppleEventManager.shared().currentAppleEvent
        if event?.eventID == kAEOpenApplication,
            event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        {
            launchedAtLogin = true
        }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "debugAtLogin") { launchedAtLogin = true }
        #endif
    }

    func applicationWillFinishLaunching(_ n: Notification) { noteLaunchEvent() }

    func applicationDidFinishLaunching(_ n: Notification) {
        UpdateController.shared.start()
        ConnectionNotifier.shared.start()
        noteLaunchEvent(); finishedLaunching = true
        let menuBarItem = UserDefaults.standard.bool(forKey: SettingKey.menuBar)
        if LaunchPolicy.showsMainWindow(byRequest: launchedByRequest, atLogin: launchedAtLogin, menuBarItem: menuBarItem) {
            AppModel.shared.openMain?()
        }
        // At login the app stays in the background.
        if !launchedAtLogin { NSApp.activate() }
        #if DEBUG
        DebugLaunch.apply()
        #endif
    }

    func applicationWillTerminate(_ n: Notification) { AppModel.shared.transfer.dropChecksums() }

    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        AppModel.shared.openMain?()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool {
        let m = AppModel.shared
        return LaunchPolicy.quitsWithLastWindow(
            menuBarItem: UserDefaults.standard.bool(forKey: SettingKey.menuBar),
            working: m.transfer.isRunning || m.bench.isRunning || m.verify.isRunning)
    }

    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        let m = AppModel.shared
        let running: (title: String, consequence: String)? =
            if m.transfer.isRunning {
                (
                    String(localized: "A transfer is still running. Quit anyway?"),
                    String(localized: "Files that are already copied will be kept.")
                )
            } else if m.bench.isRunning {
                (String(localized: "A benchmark is still running. Quit anyway?"), String(localized: "The test files will be removed."))
            } else if m.verify.isRunning {
                (
                    String(localized: "A verification is still running. Quit anyway?"),
                    String(localized: "Its result will be lost. No file was changed.")
                )
            } else {
                nil
            }
        if let running {
            let alert = NSAlert()
            alert.messageText = running.title
            alert.informativeText = running.consequence
            alert.addButton(withTitle: String(localized: "Keep Running")); alert.addButton(withTitle: String(localized: "Quit"))
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
            m.transfer.cancel(); m.bench.cancel(); m.verify.cancel()
            // Give the background threads time to remove their temporary files.
            Task { @MainActor in
                for _ in 0..<100 where m.transfer.isRunning || m.bench.isRunning || m.verify.isRunning {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                m.space.save()
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        m.space.save()
        return .terminateNow
    }
}
