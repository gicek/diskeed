import AppKit
import Observation
import ServiceManagement

@MainActor @Observable
final class FullDiskAccess {
    private static let shared = FullDiskAccess()
    private var granted = FullDiskAccess.probe()
    static var isGranted: Bool { shared.granted }
    /// Called when the app becomes active, since access may just have changed in System Settings.
    static func refresh() { let g = probe(); if g != shared.granted { shared.granted = g } }

    /// macOS offers no query, so this tries to open protected files. A refused attempt also adds the app to the list in
    /// System Settings. File locations vary by macOS version: missing files are skipped, and only a permission error counts.
    nonisolated private static func probe() -> Bool {
        let home = NSHomeDirectory()
        for p in [
            "/Library/Application Support/com.apple.TCC/TCC.db", home + "/Library/Application Support/com.apple.TCC/TCC.db",
            home + "/Library/Messages/chat.db", home + "/Library/Safari",
        ] {
            let fd = open(p, O_RDONLY)
            if fd >= 0 { close(fd); return true }
            if errno == EPERM || errno == EACCES { return false }
        }
        return false
    }
    static func openSettings() {
        refresh()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }
}

enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) throws { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
}
