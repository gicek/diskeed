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
        let menuBarItem = UserDefaults.standard.object(forKey: SettingKey.menuBar) as? Bool ?? true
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
