import Foundation

import SwiftUI

/// Keys in `UserDefaults`. Never rename them.
enum SettingKey {
    /// The values of settings that are on until the user turns them off. Every other setting is off or without a value.
    /// Registered when the app starts, so that every read gives the same answer.
    static let defaults: [String: Bool] = [menuBar: true, menuBarTransfer: true, connectionNotices: true, spaceInspector: true]
    static func registerDefaults() { UserDefaults.standard.register(defaults: defaults) }

    static let page = "page"
    static let menuBar = "menuBar"
    static let menuBarDisk = "menuBarDisk"
    static let menuBarTransfer = "menuBarTransfer"
    /// The modules of the menu bar panel, as JSON from `PanelLayout`. Without a value, the standard layout.
    static let menuBarModules = "menuBarModules"
    static let verify = "verify"
    /// Without a value, Diskeed asks when the ._ files would take up a lot of space.
    static let omitMetadataFiles = "omitMetadataFiles"
    /// Without a value, files such as .DS_Store are left out of copies to external disks and network volumes.
    static let keepSystemFiles = "keepSystemFiles"
    static let spaceInspector = "spaceInspector"
    /// On by default: a disk that is connected slower than it could be is worth a notification.
    static let connectionNotices = "connectionNotices"
    /// The connections that were told and still exist, so that the next launch does not tell them again.
    static let toldConnections = "toldConnections"
}

extension AppStorage where Value == Bool {
    /// A setting with its value from `SettingKey.defaults`, so that no view states a default of its own.
    init(setting key: String) { self.init(wrappedValue: SettingKey.defaults[key] ?? false, key) }
}
