import DiskeedCore
import SwiftUI
import UniformTypeIdentifiers

/// Arranges the menu bar panel: the panel itself with live data on the left, the modules to add and the options of the
/// selected one on the right.
struct PanelEditor: View {
    static let windowID = "panelEditor"
    @Environment(AppModel.self) private var model
    @State private var selection: UUID?
    @State private var dragging: Dragged?
    private let store = PanelStore.shared

    enum Dragged: Equatable { case module(UUID), kind(PanelModule.Kind) }

    var body: some View {
        HStack(spacing: 0) {
            preview.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            VStack(spacing: 0) {
                library
                Divider()
                inspector.padding(16).frame(height: 236, alignment: .top)
            }
            .frame(width: 340)
        }
        .frame(minWidth: 840, minHeight: 600)
        .navigationTitle("Edit Menu Bar Panel")
        .toolbar {
            ToolbarItem {
                Menu {
                    ForEach(PanelLayout.Preset.allCases, id: \.self) { p in
                        Button(p.title) {
                            withAnimation(.smooth(duration: 0.3)) { store.layout = .preset(p) }
                            selection = nil
                        }
                    }
                } label: {
                    Label("Presets", systemImage: "square.grid.2x2")
                }
                .help("Replace the modules with a preset")
            }
        }
        .onDeleteCommand { if let s = selection { remove(s) } }
    }

    // MARK: Preview

    private var preview: some View {
        ScrollView {
            VStack(spacing: 14) {
                Text("Drag modules to arrange them. Click one to change its size or disk.").font(.callout).foregroundStyle(.secondary)
                panel
            }
            .padding(.vertical, 28).frame(maxWidth: .infinity)
        }
        .background(
            LinearGradient(
                colors: [Color.accentColor.opacity(0.14), Color.accentColor.opacity(0.03)], startPoint: .topLeading,
                endPoint: .bottomTrailing)
        )
        .contentShape(.rect).onTapGesture { selection = nil }
        .onDrop(of: [.text], delegate: EndDrop(editor: self, target: nil, resetsOnly: true))
    }

    /// The panel as the menu bar shows it, with the buttons at the bottom for reference.
    private var panel: some View {
        VStack(spacing: 0) {
            VStack(spacing: PanelMetrics.gap) {
                PanelGrid(layout: store.layout) { m in cell(m) }
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])).foregroundStyle(.tertiary)
                    .overlay {
                        Text(store.layout.modules.isEmpty ? "Drag modules here from the library" : "Drop here to add at the end")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(height: store.layout.modules.isEmpty ? PanelMetrics.small : 40)
                    .onDrop(of: [.text], delegate: EndDrop(editor: self, target: nil))
            }
            .padding(PanelMetrics.inset)
            Divider()
            HStack(spacing: 2) {
                Button("Open Diskeed") {}.buttonStyle(PanelButtonStyle(kind: .text))
                Spacer()
                ForEach(["slider.horizontal.3", "gearshape", "power"], id: \.self) { symbol in
                    Button {
                    } label: {
                        Image(systemName: symbol)
                    }.buttonStyle(PanelButtonStyle(kind: .icon))
                }
            }
            .allowsHitTesting(false).padding(.horizontal, 16).frame(height: PanelMetrics.footer).accessibilityHidden(true)
        }
        .frame(width: PanelMetrics.width)
        .background(.background, in: .rect(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.14), radius: 18, y: 6)
    }

    private func cell(_ m: PanelModule) -> some View {
        let selected = selection == m.id
        let module = PanelModuleView(module: m).allowsHitTesting(false)
            // Stays in place while it is dragged, faded, so that the place it moves to is clear.
            .opacity(dragging == .module(m.id) ? 0.35 : 1)
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5)
            }
            .contentShape(.rect(cornerRadius: 12))
            .onTapGesture { selection = m.id }
            .onDrag {
                dragging = .module(m.id); selection = m.id
                return NSItemProvider(object: m.id.uuidString as NSString)
            } preview: {
                DragImage { PanelModuleView(module: m).environment(model) }
                    .frame(width: m.size == .small ? PanelMetrics.half : PanelMetrics.width - 2 * PanelMetrics.inset)
            }
            .onDrop(of: [.text], delegate: EndDrop(editor: self, target: m.id))
            .contextMenu { actions(m) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Fmt.list([m.kind.title, m.volumeName].compactMap { $0 }))
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        // Beside the module, not inside it: a view that can be dragged takes the clicks of the buttons it holds.
        return module.overlay(alignment: .topLeading) {
            if selected {
                Button {
                    remove(m.id)
                } label: {
                    Image(systemName: "minus.circle.fill").font(.title3).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.secondary).frame(width: 24, height: 24).contentShape(.circle)
                }
                .buttonStyle(.plain).offset(x: -9, y: -9).help("Remove").accessibilityLabel("Remove")
            }
        }
    }

    @ViewBuilder
    private func actions(_ m: PanelModule) -> some View {
        if m.kind.sizes.count > 1 {
            Picker("Size", selection: sizeBinding(m.id)) { ForEach(m.kind.sizes, id: \.self) { Text($0.title).tag($0) } }
        }
        Button("Move Up") { withAnimation(.smooth(duration: 0.25)) { store.layout.shift(m.id, by: -1) } }
        Button("Move Down") { withAnimation(.smooth(duration: 0.25)) { store.layout.shift(m.id, by: 1) } }
        Divider()
        Button("Remove") { remove(m.id) }
    }

    // MARK: Library

    private var library: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(PanelGroup.allCases, id: \.self) { g in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(g.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 4)
                        ForEach(g.kinds, id: \.self) { item($0) }
                    }
                }
            }
            .padding(16)
        }
    }

    private func item(_ k: PanelModule.Kind) -> some View {
        let can = store.layout.canAdd(k)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: k.symbol).font(.body.weight(.medium)).foregroundStyle(.white)
                .frame(width: 30, height: 30).background(Color.accentColor.gradient, in: .rect(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(k.title).font(.callout.weight(.medium))
                    ForEach(k.sizes, id: \.self) { s in
                        Text(s.title).font(.caption2).foregroundStyle(.secondary).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.fill.tertiary, in: .capsule)
                    }
                }
                Text(k.summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button {
                add(k, before: nil)
            } label: {
                Image(systemName: can ? "plus.circle.fill" : "checkmark.circle").font(.title3)
                    .foregroundStyle(can ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
            }
            .buttonStyle(.plain).disabled(!can).help(can ? "Add to the panel" : "Already in the panel")
            .accessibilityLabel(can ? "Add to the panel" : "Already in the panel")
        }
        .padding(10).background(Color.cardFill, in: .rect(cornerRadius: 10, style: .continuous))
        .contentShape(.rect)
        .onDrag {
            guard can else { return NSItemProvider() }
            dragging = .kind(k)
            return NSItemProvider(object: k.rawValue as NSString)
        } preview: {
            DragImage {
                Label(k.title, systemImage: k.symbol).font(.callout.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 10)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Inspector

    @ViewBuilder
    private var inspector: some View {
        if let id = selection, let m = store.layout.modules.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: m.kind.symbol).foregroundStyle(Color.accentColor).frame(width: 20)
                    Text(m.kind.title).font(.headline)
                    Spacer()
                    Button("Remove", systemImage: "trash") { remove(m.id) }.labelStyle(.iconOnly).buttonStyle(.borderless)
                        .help("Remove")
                }
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    if m.kind.sizes.count > 1 {
                        GridRow {
                            Text("Size").foregroundStyle(.secondary)
                            Picker("Size", selection: sizeBinding(m.id)) {
                                ForEach(m.kind.sizes, id: \.self) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented).labelsHidden()
                        }
                    }
                    if m.kind.target != .none {
                        GridRow {
                            Text(m.kind.target == .networkVolume ? "Volume" : "Disk").foregroundStyle(.secondary)
                            volumePicker(m)
                        }
                    }
                    if !m.kind.rowChoices.isEmpty {
                        GridRow {
                            Text("Rows").foregroundStyle(.secondary)
                            Picker("Rows", selection: rowsBinding(m.id)) {
                                ForEach(m.kind.rowChoices, id: \.self) { Text(verbatim: "\($0)").tag($0) }
                            }
                            .pickerStyle(.segmented).labelsHidden()
                        }
                    }
                    GridRow {
                        Text("Order").foregroundStyle(.secondary)
                        HStack {
                            Button("Move Up", systemImage: "arrow.up") {
                                withAnimation(.smooth(duration: 0.25)) { store.layout.shift(m.id, by: -1) }
                            }
                            .disabled(store.layout.modules.first?.id == m.id)
                            Button("Move Down", systemImage: "arrow.down") {
                                withAnimation(.smooth(duration: 0.25)) { store.layout.shift(m.id, by: 1) }
                            }
                            .disabled(store.layout.modules.last?.id == m.id)
                        }
                    }
                }
                Text(m.kind.summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "cursorarrow.click.2").font(.title2).foregroundStyle(.tertiary)
                Text("Select a module in the panel to change its size, disk or order.").font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func volumePicker(_ m: PanelModule) -> some View {
        let choices = model.volumes.filter(m.kind.accepts)
        let missing = m.volume.flatMap { key in choices.contains { $0.panelKey == key } ? nil : key }
        return Picker("Disk", selection: volumeBinding(m.id)) {
            Text(m.kind.automaticTitle).tag(String?.none)
            Divider()
            ForEach(choices) { v in Text(v.name).tag(Optional(v.panelKey)) }
            if let missing {
                Text(String(localized: "\(m.volumeName ?? "—") (not connected)")).tag(Optional(missing))
            }
        }
        .labelsHidden()
    }

    // MARK: Changes

    private func sizeBinding(_ id: UUID) -> Binding<PanelModule.Size> {
        Binding(
            get: { store.layout.modules.first { $0.id == id }?.size ?? .small },
            set: { s in withAnimation(.smooth(duration: 0.25)) { store.layout.update(id) { $0.size = s } } })
    }
    private func rowsBinding(_ id: UUID) -> Binding<Int> {
        Binding(get: { store.layout.modules.first { $0.id == id }?.rowCount ?? 4 }, set: { r in store.layout.update(id) { $0.rows = r } })
    }
    private func volumeBinding(_ id: UUID) -> Binding<String?> {
        Binding(
            get: { store.layout.modules.first { $0.id == id }?.volume },
            set: { key in
                let name = model.volumes.first { $0.panelKey == key }?.name
                store.layout.update(id) { m in
                    m.volume = key
                    if key == nil || name != nil { m.volumeName = name }
                }
            })
    }

    fileprivate func add(_ k: PanelModule.Kind, before target: UUID?) {
        let m = PanelModule(k)
        withAnimation(.smooth(duration: 0.3)) { if store.layout.add(m, before: target) { selection = m.id } }
    }

    private func remove(_ id: UUID) {
        withAnimation(.smooth(duration: 0.25)) { store.layout.remove(id) }
        if selection == id { selection = nil }
    }

    /// Puts the dragged module in the place of the one under the pointer, so the panel shows the result while dragging.
    fileprivate func move(_ id: UUID, over target: UUID?) {
        let ids = store.layout.modules.map(\.id)
        guard id != target, let from = ids.firstIndex(of: id) else { return }
        var before = target
        if let target, let to = ids.firstIndex(of: target), from < to { before = to + 1 < ids.count ? ids[to + 1] : nil }
        guard before != (from + 1 < ids.count ? ids[from + 1] : nil) else { return }
        withAnimation(.smooth(duration: 0.25)) { store.layout.move(id, before: before) }
    }

    /// Handles a drop on a module, on the space at the end, or anywhere else in the preview.
    private struct EndDrop: DropDelegate {
        let editor: PanelEditor, target: UUID?
        var resetsOnly = false

        func dropEntered(info: DropInfo) {
            guard !resetsOnly, case .module(let id) = editor.dragging else { return }
            editor.move(id, over: target)
        }
        func dropUpdated(info: DropInfo) -> DropProposal? {
            // Over the backdrop the drop does nothing, but is accepted so that the dragged module is shown again.
            DropProposal(operation: resetsOnly ? .move : editor.dragging.map { if case .kind = $0 { .copy } else { .move } } ?? .cancel)
        }
        func performDrop(info: DropInfo) -> Bool {
            defer { editor.dragging = nil }
            guard !resetsOnly else { return true }
            if case .kind(let k) = editor.dragging { editor.add(k, before: target) }
            return editor.dragging != nil
        }
    }
}

/// What the pointer carries while dragging: the module on a background of its own, so that it does not mix with the
/// panel below it.
private struct DragImage<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content.background(.background, in: .rect(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2))
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
            .padding(12)
    }
}
