import AppKit
import DiskeedCore

/// Open panels for files and folders.
@MainActor
enum FolderPanel {
    static func destination() -> URL? {
        let panel = folders(prompt: String(localized: "Copy Here"))
        panel.canCreateDirectories = true
        panel.message = String(localized: "Choose a destination folder")
        return run(panel).first
    }

    static func analyze() -> URL? { run(folders(prompt: String(localized: "Analyze"))).first }

    static func sources() -> [URL] {
        let panel = folders(prompt: String(localized: "Choose"))
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose the files or folders to copy")
        return run(panel)
    }

    static func copies() -> URL? {
        let panel = folders(prompt: String(localized: "Choose"))
        panel.message = String(localized: "Choose the folder that holds the copies")
        return run(panel).first
    }

    static func originals() -> [URL] {
        let panel = folders(prompt: String(localized: "Choose"))
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose the originals, or a list of checksums")
        return run(panel)
    }

    /// Where to save a list of checksums. The panel asks before it replaces a file.
    static func checksums(name: String, in folder: URL?) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name + "." + ChecksumManifest.fileExtension
        panel.directoryURL = folder
        panel.message = String(localized: "The paths in the list are relative to the folder of the items.")
        return panel.runModal() == .OK ? panel.url : nil
    }

    private static func folders(prompt: String) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = prompt
        return panel
    }

    private static func run(_ panel: NSOpenPanel) -> [URL] { panel.runModal() == .OK ? panel.urls : [] }
}
