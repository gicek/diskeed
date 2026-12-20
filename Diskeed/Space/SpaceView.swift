import DiskeedCore
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct SpaceView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: String?
    @State private var hovered: SpaceItem?
    @State private var preview: URL?
    @AppStorage(setting: SettingKey.spaceInspector) private var showList

    var body: some View {
        let s = model.space
        Group {
            if s.root == nil {
                start
            } else if s.isScanning {
                ScanningView()
            } else if !s.isReady {
                ContentUnavailableView {
                    Label("Scan stopped", systemImage: "stop.circle")
                } actions: {
                    Button("Scan Again") { rescan() }; Button("Choose Another Location") { s.close() }
                }
            } else if s.shownMode == .files {
                files(s)
            } else {
                map(s)
            }
        }
        .navigationTitle(
            s.root == nil || s.isScanning ? String(localized: "Space") : s.breadcrumbs.last?.name ?? String(localized: "Space")
        )
        .navigationSubtitle(subtitle(s))
        .toolbar { toolbar(s) }
        .quickLookPreview($preview)
        .onAppear { s.appeared() }
        .onDisappear { s.disappeared() }
        .onChange(of: s.path) {
            selection = nil; hovered = nil
        }
    }

    private func rescan() { if let r = model.space.root { model.space.open(r, rescan: true) } }

    private func subtitle(_ s: SpaceModel) -> String {
        if s.root == nil { return String(localized: "See what takes up space on your disks") }
        if s.isScanning { return String(localized: "Scanning \(s.rootName)") }
        return s.total.map { Fmt.list([Fmt.bytes($0.allocated), String(localized: "\($0.files) files")]) } ?? ""
    }

    @ToolbarContentBuilder private func toolbar(_ s: SpaceModel) -> some ToolbarContent {
        @Bindable var s = s
        if s.root != nil {
            ToolbarItemGroup(placement: .navigation) {
                let up = s.breadcrumbs.dropLast().last
                Button("Up", systemImage: "chevron.left") { if let up, s.isReady { s.navigate(up.path) } else { s.close() } }
                    .help(up == nil ? "Choose another location" : "Up one level (⌘↑)").keyboardShortcut(.upArrow)
            }
            if s.isReady {
                ToolbarItem {
                    Picker("View", selection: $s.mode) {
                        Label("Folders", systemImage: "square.grid.3x3.topleft.filled").tag(SpaceModel.Mode.folders)
                        Label("Largest Files", systemImage: "doc.text.magnifyingglass").tag(SpaceModel.Mode.files)
                    }
                    .pickerStyle(.segmented).help("Folders or largest files")
                }
                ToolbarGap()
                ToolbarItemGroup {
                    Button("Scan Again", systemImage: "arrow.clockwise") { rescan() }.help("Scan again (⌘R)").keyboardShortcut("r")
                    if s.mode == .folders {
                        Button("List", systemImage: "sidebar.trailing") { showList.toggle() }.help(
                            showList ? "Hide the list" : "Show the list")
                    }
                }
            }
        } else {
            ToolbarItem { Button("Choose Folder", systemImage: "folder.badge.plus") { pick() }.help("Analyze another folder") }
        }
    }

    // MARK: Start page

    private var start: some View {
        Page(maxWidth: 860) {
            if let e = model.space.error { FindingList(findings: [Finding(.warning, String(localized: "The scan could not start"), e)]) }
            PageSection("Disks") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 14)], spacing: 14) {
                    ForEach(model.volumes) { v in
                        Button {
                            model.space.open(v.scanRoot)
                        } label: {
                            Card {
                                HStack(spacing: 16) {
                                    ZStack {
                                        Circle().stroke(.fill.tertiary, lineWidth: 8)
                                        Circle().trim(from: 0, to: v.usedFraction).stroke(
                                            v.capacityColor.gradient, style: StrokeStyle(lineWidth: 8, lineCap: .round)
                                        ).rotationEffect(.degrees(-90))
                                        Text(Fmt.percent(v.usedFraction)).font(.callout.weight(.semibold)).monospacedDigit()
                                    }
                                    .frame(width: 64, height: 64)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(v.name).font(.headline).lineLimit(1)
                                        Text("\(Fmt.bytes(v.used)) used").foregroundStyle(.secondary)
                                        Text("\(Fmt.bytes(v.available)) available").foregroundStyle(.secondary)
                                    }
                                    .font(.callout).monospacedDigit()
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            PageSection("Common Folders") {
                Card(padding: 6) {
                    VStack(spacing: 0) {
                        folder("Home", NSHomeDirectory())
                        folder("Downloads", NSHomeDirectory() + "/Downloads")
                        folder("Applications", "/Applications")
                    }
                }
            }
            if !FullDiskAccess.isGranted { accessHint }
        }
    }

    private func folder(_ name: LocalizedStringKey, _ path: String) -> some View {
        Button {
            model.space.open(path)
        } label: {
            HStack(spacing: 12) {
                Image(nsImage: FileIcons.icon(path)).resizable().frame(width: 30, height: 30)
                Text(name); Spacer()
                Text((path as NSString).abbreviatingWithTildeInPath).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.callout).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var accessHint: some View {
        Card {
            HStack(spacing: 14) {
                Image(systemName: "lock.shield").font(.title2).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Grant Full Disk Access for complete results").font(.headline)
                    Text("Reopen Diskeed after granting it.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open System Settings") { FullDiskAccess.openSettings() }
            }
        }
    }

    private func pick() {
        if let folder = FolderPanel.analyze() { model.space.open(folder.path) }
    }

    // MARK: Results

    private func map(_ s: SpaceModel) -> some View {
        Group {
            if s.items.contains(where: { $0.allocated > 0 }) {
                TreemapView(items: s.items, nested: s.nested, hues: s.hues, selection: $selection, hovered: $hovered) {
                    if $0.isDirectory { s.navigate($0.path) } else { s.reveal($0) }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            } else {
                ContentUnavailableView("This folder is empty", systemImage: "folder")
            }
        }
        .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
        .bottomBar { pathBar(s) }
        .inspector(isPresented: $showList) { itemList(s).inspectorColumnWidth(min: 260, ideal: 310, max: 440) }
    }

    private func files(_ s: SpaceModel) -> some View {
        itemList(s).bottomBar { pathBar(s) }
    }

    private func itemList(_ s: SpaceModel) -> some View {
        let top = max(1, s.items.first?.allocated ?? 1), isFiles = s.shownMode == .files
        // Empty items do not matter here, so only their number is shown. Unreadable ones stay in the list.
        let useful = s.items.filter { $0.allocated > 0 || $0.denied }, empty = s.items.count - useful.count
        let shown = Array(useful.prefix(500))
        return List(selection: $selection) {
            ForEach(shown) { i in
                HStack(spacing: 10) {
                    if isFiles {
                        Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: (i.name as NSString).pathExtension) ?? .data))
                            .resizable().frame(width: 28, height: 28)
                    } else {
                        Image(systemName: i.isDirectory ? "folder.fill" : "doc.fill").foregroundStyle(hue(s, i)).frame(width: 20)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(i.name).lineLimit(1).truncationMode(.middle)
                            if i.denied {
                                Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary).help("No permission to read")
                            }
                            Spacer(minLength: 6)
                            Text(Fmt.bytes(i.allocated)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                        }
                        if isFiles {
                            Text(
                                (DataVolume.display((i.path as NSString).deletingLastPathComponent) as NSString).abbreviatingWithTildeInPath
                            ).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        } else {
                            Meter(fraction: Double(i.allocated) / Double(top), color: hue(s, i), height: 4)
                        }
                    }
                }
                .padding(.vertical, 3).tag(i.path).help(help(i))
            }
            if useful.count > 500 { Text("\(useful.count - 500) more smaller items").font(.callout).foregroundStyle(.secondary) }
            if empty > 0 { Text("\(empty) items without any size are not listed").font(.callout).foregroundStyle(.tertiary) }
        }
        .id(s.listKey)
        .onKeyPress(.space) {
            guard let p = selection else { return .ignored }
            preview = URL(fileURLWithPath: DataVolume.display(p)); return .handled
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let i = shown.first(where: { ids.contains($0.path) }) {
                if i.isDirectory { Button("Open", systemImage: "arrow.down.right") { s.navigate(i.path) } }
                Button("Quick Look", systemImage: "eye") { preview = URL(fileURLWithPath: DataVolume.display(i.path)) }
                Button("Show in Finder", systemImage: "folder") { s.reveal(i) }
                Button("Copy Path", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(DataVolume.display(i.path), forType: .string)
                }
                Divider()
                Button("Move to Trash…", systemImage: "trash", role: .destructive) { s.trash(i) }
                Button("Delete Immediately…", systemImage: "trash.slash", role: .destructive) {
                    DeletePanels.shared.start([DataVolume.display(i.path)])
                }
            }
        } primaryAction: { ids in
            if let i = shown.first(where: { ids.contains($0.path) }) { if i.isDirectory { s.navigate(i.path) } else { s.reveal(i) } }
        }
    }

    private func hue(_ s: SpaceModel, _ i: SpaceItem) -> Color { s.hues[i.path].map { Color.categorical[$0] } ?? .gray }

    private func help(_ i: SpaceItem) -> String {
        var parts = [String(localized: "\(Fmt.bytes(i.allocated)) on disk"), String(localized: "\(Fmt.bytes(i.logical)) of content")]
        if i.isDirectory { parts.append(String(localized: "\(i.files) files")) }
        return Fmt.list(parts)
    }

    private func pathBar(_ s: SpaceModel) -> some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    let crumbs = s.breadcrumbs
                    ForEach(Array(crumbs.enumerated()), id: \.offset) { i, c in
                        if i > 0 { Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary) }
                        Button(c.name) { s.navigate(c.path) }.buttonStyle(.plain).foregroundStyle(
                            i == crumbs.count - 1 ? .primary : .secondary)
                    }
                }
            }
            if let h = hovered, s.mode == .folders {
                HStack(spacing: 8) {
                    Text(h.name).lineLimit(1).truncationMode(.middle); Text(Fmt.bytes(h.allocated)).foregroundStyle(.secondary)
                }.fontWeight(.medium).frame(maxWidth: 300, alignment: .trailing)
            } else {
                if let g = gap(s) {
                    Text("\(Fmt.bytes(g)) not listed").foregroundStyle(.secondary).help(
                        "The used space of the volume minus the scanned total. Typical causes are the system volume, APFS snapshots, virtual memory and folders that cannot be read."
                    ).fixedSize()
                }
                if s.progress.denied > 0 {
                    Button {
                        FullDiskAccess.openSettings()
                    } label: {
                        Label("\(s.progress.denied) unreadable", systemImage: "lock.fill")
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).fixedSize().help(
                        "Some folders cannot be read. Click to open System Settings and grant Full Disk Access.")
                }
                HStack(spacing: 5) {
                    Circle().fill(.green).frame(width: 7, height: 7); Text("Live")
                }.foregroundStyle(.secondary).fixedSize()
                    .help(s.updated.map { String(localized: "Last updated \($0.formatted(date: .omitted, time: .standard))") } ?? "")
            }
        }
        .font(.callout).monospacedDigit().padding(.horizontal, 16).padding(.vertical, 9)
        .glassCapsule().padding(.horizontal, 16).padding(.bottom, 12)
    }
    private func gap(_ s: SpaceModel) -> Int64? {
        guard let v = model.volumes.first(where: { $0.scanRoot == s.root }) else { return nil }
        return BreakdownPolicy.uncounted(used: v.used, counted: s.progress.allocated)
    }
}

private struct ScanningView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let s = model.space, p = s.progress
        let used = model.volumes.first { $0.scanRoot == s.root }?.used
        VStack(spacing: 20) {
            Image(systemName: "square.grid.3x3.topleft.filled").font(.system(size: 44, weight: .light)).foregroundStyle(Color.accentColor)
                .symbolEffect(.pulse)
            VStack(spacing: 4) {
                Text(Fmt.bytes(p.allocated)).font(.system(size: 48, weight: .semibold, design: .rounded)).monospacedDigit()
                    .contentTransition(.numericText())
                Text("\(p.files) files").font(.title3).foregroundStyle(.secondary).monospacedDigit()
            }
            Group {
                if let used, used > 0 {
                    ProgressView(value: min(0.99, Double(p.allocated) / Double(used)))
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            .frame(width: 320)
            Text(p.current.isEmpty ? " " : p.current).font(.callout).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle).frame(
                maxWidth: 460)
            Button("Stop") { s.stop() }.glassButton().controlSize(.large)
        }
        .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
