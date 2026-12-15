import AppKit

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

    private static func folders(prompt: String) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = prompt
        return panel
    }

    private static func run(_ panel: NSOpenPanel) -> [URL] { panel.runModal() == .OK ? panel.urls : [] }
}
