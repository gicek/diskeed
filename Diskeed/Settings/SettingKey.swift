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
    /// Without a value, files such as .DS_Store are left out of copies to external disks and network volumes.
    static let keepSystemFiles = "keepSystemFiles"
    static let spaceInspector = "spaceInspector"
    /// Without a value, a disk that is connected slower than it could be is worth a notification.
    static let connectionNotices = "connectionNotices"
    /// The connections that were told and still exist, so that the next launch does not tell them again.
    static let toldConnections = "toldConnections"
}
