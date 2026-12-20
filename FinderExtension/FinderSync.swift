import AppKit
import DiskeedCore
import FinderSync

/// The Finder context menu. It only collects paths and opens the app. It never reads or writes files.
final class FinderSync: FIFinderSync {
    /// Finder returns only the tag of a chosen item, which is the index of its destination here.
    private var targets: [String] = []
    /// The items that were right-clicked when the menu opened.
    private var subjects: [URL] = []

    override init() {
        super.init()
        watchFolders()
        // A disk that is connected later needs its own entry as well.
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(self, selector: #selector(volumesChanged), name: name, object: nil)
        }
    }

    deinit { NSWorkspace.shared.notificationCenter.removeObserver(self) }

    /// Finder asks the extension only about folders below these. The root alone does not cover other volumes: Finder
    /// matches them by volume, so every mounted volume is listed by its mount point.
    ///
    /// Finder also draws the icon of the app on each of them in its sidebar, except on the startup disk. The app
    /// therefore names a disk symbol as its icon for this purpose (`CFBundleSymbolName` in `project.yml`).
    private func watchFolders(without ejected: URL? = nil) {
        let volumes = Self.mounts(writable: false).filter { $0.standardizedFileURL.path != ejected?.standardizedFileURL.path }
        FIFinderSyncController.default().directoryURLs = Set([URL(fileURLWithPath: "/")] + volumes)
    }

    /// The system can still list a volume while its ejection is announced, so that one is left out by name.
    @objc private func volumesChanged(_ note: Notification) {
        let ejected = note.name == NSWorkspace.didUnmountNotification ? note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL : nil
        watchFolders(without: ejected)
    }

    /// Adds a single entry to the menu of Finder. All commands are in its submenu.
    /// Finder draws a separator from an extension as an empty row, so the submenu has none.
    override func menu(for kind: FIMenuKind) -> NSMenu {
        let menu = NSMenu(title: ""), sub = NSMenu(title: ""), c = FIFinderSyncController.default()
        targets = []; subjects = []
        switch kind {
        case .contextualMenuForItems:
            subjects = c.selectedItemURLs() ?? []
            guard !subjects.isEmpty else { return menu }
            sub.addItem(item(String(localized: "View Info"), #selector(info(_:)), "info.circle"))
            for v in Self.volumes() where !subjects.allSatisfy({ Self.isOn($0, v) }) {
                let i = item(String(localized: "Copy to \(v.lastPathComponent)"), #selector(copySelection(_:)), "externaldrive")
                i.tag = targets.count; targets.append(v.path); sub.addItem(i)
            }
            let other = item(String(localized: "Copy to…"), #selector(copySelection(_:)), "doc.on.doc")
            other.tag = -1; sub.addItem(other)
            if subjects.count == 1, Self.isFolder(subjects[0]) {
                addPaste(sub, String(localized: "Paste into “\(subjects[0].lastPathComponent)”"), subjects[0])
            }
            let isList = CopyRequest(.verify, sources: subjects.map(\.path)).checksumList != nil
            sub.addItem(
                item(
                    isList ? String(localized: "Check the Checksums") : String(localized: "Verify a Copy…"), #selector(verify(_:)),
                    "checkmark.shield"))
            // Whole volumes cannot be deleted, so they get no entry. The app asks before anything is deleted.
            let roots = Set(Self.volumes().map(\.path))
            if !subjects.contains(where: { roots.contains($0.path) }) {
                sub.addItem(item(String(localized: "Delete Immediately…"), #selector(deleteImmediately(_:)), "trash"))
            }
        case .contextualMenuForContainer, .contextualMenuForSidebar:
            guard let t = c.targetedURL() else { return menu }
            subjects = [t]
            sub.addItem(item(String(localized: "View Info"), #selector(info(_:)), "info.circle"))
            addPaste(sub, String(localized: "Paste Here"), t)
        default: return menu
        }
        if subjects.count == 1, Self.volumes().contains(where: { $0.path == subjects[0].path }) {
            sub.addItem(item(String(localized: "Benchmark"), #selector(benchmark(_:)), "gauge.with.dots.needle.67percent"))
        }
        let root = NSMenuItem(title: String(localized: "Use Diskeed"), action: nil, keyEquivalent: "")
        root.image = Self.logo; root.submenu = sub
        menu.addItem(root)
        return menu
    }
    private static func isOn(_ u: URL, _ v: URL) -> Bool { u.path == v.path || u.path.hasPrefix(v.path + "/") }

    private func addPaste(_ menu: NSMenu, _ title: String, _ folder: URL) {
        // Checks the type only. Reading the content here would access the pasteboard on every right-click.
        guard NSPasteboard.general.availableType(from: [.fileURL]) != nil else { return }
        let i = item(title, #selector(paste(_:)), "doc.on.clipboard")
        i.tag = targets.count; targets.append(folder.path); menu.addItem(i)
    }
    private func item(_ t: String, _ a: Selector, _ symbol: String) -> NSMenuItem {
        let i = NSMenuItem(title: t, action: a, keyEquivalent: ""); i.target = self; i.image = icon(symbol); return i
    }
    private func icon(_ n: String) -> NSImage? { NSImage(systemSymbolName: n, accessibilityDescription: nil) }

    /// The logo at the size of the symbols in the same menu, slightly inset to match their optical weight.
    /// Finder copies the menu to its own process, so the image carries finished bitmaps instead of a drawing handler.
    private static let logo: NSImage = {
        let side = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)?.size.height ?? 16
        let img = NSImage(size: NSSize(width: side, height: side))
        for scale in [1, 2, 3] {
            let px = Int((side * CGFloat(scale)).rounded())
            guard
                let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                let c = NSGraphicsContext(bitmapImageRep: rep)?.cgContext
            else { continue }
            rep.size = img.size
            c.addPath(
                LogoGlyph.path(in: CGRect(x: 0, y: 0, width: px, height: px).insetBy(dx: CGFloat(scale) * 0.5, dy: CGFloat(scale) * 0.5)))
            c.setFillColor(.black)
            c.fillPath()
            img.addRepresentation(rep)
        }
        img.isTemplate = true
        return img
    }()

    @objc func info(_ s: NSMenuItem) { send(.info, subjects) }
    @objc func benchmark(_ s: NSMenuItem) { send(.benchmark, subjects) }
    @objc func verify(_ s: NSMenuItem) { send(.verify, subjects) }
    @objc func deleteImmediately(_ s: NSMenuItem) { send(.delete, subjects) }
    @objc func copySelection(_ s: NSMenuItem) {
        if s.tag >= 0, !targets.indices.contains(s.tag) { return NSSound.beep() }
        send(.copy, subjects, s.tag < 0 ? nil : targets[s.tag])
    }
    @objc func paste(_ s: NSMenuItem) {
        guard targets.indices.contains(s.tag) else { return }
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        send(.copy, urls.map { ($0 as NSURL).filePathURL ?? $0 }, targets[s.tag])
    }
    private func send(_ action: CopyRequest.Action, _ urls: [URL], _ destination: String? = nil) {
        guard !urls.isEmpty, let u = CopyRequest(action, sources: urls.map(\.path), destination: destination).post() else {
            NSSound.beep(); return
        }
        NSWorkspace.shared.open(u)
    }

    /// Writable volumes in /Volumes, which can be the destination of a copy.
    static func volumes() -> [URL] { mounts(writable: true) }

    /// Volumes in /Volumes that Finder shows. Uses cached mount information, so a disconnected network volume does not
    /// block the menu.
    private static func mounts(writable: Bool) -> [URL] {
        let n = getfsstat(nil, 0, MNT_NOWAIT)
        guard n > 0 else { return [] }
        let empty = statfs()
        var fs = Array(repeating: empty, count: Int(n) + 4)
        let got = getfsstat(&fs, Int32(fs.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        return fs.prefix(Int(max(0, got))).compactMap { f in
            var f = f
            guard f.f_flags & UInt32(MNT_DONTBROWSE | (writable ? MNT_RDONLY : 0)) == 0 else { return nil }
            let p = withUnsafePointer(to: &f.f_mntonname) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            return p.hasPrefix("/Volumes/") ? URL(fileURLWithPath: p) : nil
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    private static func isFolder(_ u: URL) -> Bool {
        let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return (v?.isDirectory ?? u.hasDirectoryPath) && v?.isPackage != true
    }
}
