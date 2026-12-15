import Foundation

/// Keys in `UserDefaults`. Never rename them.
enum SettingKey {
    static let page = "page"
    static let menuBar = "menuBar"
    static let menuBarDisk = "menuBarDisk"
    static let menuBarTransfer = "menuBarTransfer"
    static let verify = "verify"
    /// Without a value, Diskeed asks when the ._ files would take up a lot of space.
    static let omitMetadataFiles = "omitMetadataFiles"
    static let spaceInspector = "spaceInspector"
}
