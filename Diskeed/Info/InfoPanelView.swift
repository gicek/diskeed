import DiskeedCore
import SwiftUI

struct InfoPanelView: View {
    static let width: CGFloat = 380
    @Environment(AppModel.self) private var model
    let info: InfoModel, close: () -> Void

    var body: some View {
        let s = info.summary
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: info.icon).resizable().interpolation(.high).frame(width: 52, height: 52).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.title).font(.title3.weight(.semibold)).lineLimit(2).truncationMode(.middle)
                    Text(info.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    let p = Fmt.bytes(s.allocated).split(separator: " ")
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(p[0]).font(.system(size: 40, weight: .semibold, design: .rounded)).monospacedDigit().contentTransition(
                            .numericText())
                        Text(p[1]).font(.system(size: 17, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !s.finished { ProgressView().controlSize(.small) }
                }
                Text(counts(s))
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            if showsKinds(s) { KindBar(kinds: s.kinds) }
            if s.children.count > 1 { largest(s) }
            copyTargets(s)
            if info.created != nil || info.modified != nil || s.denied > 0 {
                VStack(spacing: 6) {
                    if let d = info.modified { line("Modified", date(d)) }
                    if let d = info.created { line("Created", date(d)) }
                    if s.denied > 0 { line("Unreadable", String(localized: "\(s.denied) folders, not counted")) }
                }
            }
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(info.paths.map { URL(fileURLWithPath: $0) }) }
                Spacer()
                if info.paths.count == 1, let c = isFolder {
                    Button("Open in Space") {
                        close(); model.showSpace(c)
                    }.buttonStyle(.glassProminent)
                }
            }
            .buttonStyle(.glass).buttonBorderShape(.capsule)
        }
        .padding(20).padding(.top, 16)
        .frame(width: Self.width, alignment: .leading)
        .background(.regularMaterial)
        .onExitCommand(perform: close)
    }

    private var isFolder: String? {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: info.paths[0], isDirectory: &d) && d.boolValue ? info.paths[0] : nil
    }
    /// The bar says nothing when almost every file is of an unknown type.
    private func showsKinds(_ s: FolderSummary) -> Bool {
        s.files > 1 && s.allocated > 0 && Double(s.kinds[FolderSummary.Kind.other.rawValue]) < Double(s.allocated) * 0.95
    }
    private func date(_ d: Date) -> String { d.formatted(.dateTime.year().month().day().hour().minute()) }
    private func counts(_ s: FolderSummary) -> String {
        var parts = [String(localized: "\(s.files) files")]
        if s.folders > 0 { parts.append(String(localized: "\(s.folders) folders")) }
        if abs(s.allocated - s.logical) * 50 > s.allocated { parts.append(String(localized: "\(Fmt.bytes(s.logical)) of content")) }
        return Fmt.list(parts)
    }
    private func line(_ a: LocalizedStringKey, _ b: String) -> some View {
        HStack {
            Text(a).foregroundStyle(.secondary); Spacer(); Text(b).monospacedDigit()
        }.font(.callout)
    }

    private func largest(_ s: FolderSummary) -> some View {
        let top = s.largest, most = max(1, top.first?.allocated ?? 1)
        return VStack(alignment: .leading, spacing: 9) {
            Text("Largest Items").font(.callout.weight(.semibold))
            ForEach(top) { c in
                HStack(spacing: 8) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: c.path)).resizable().frame(width: 18, height: 18)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(c.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 10)
                            Text(Fmt.bytes(c.allocated)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .font(.callout)
                        Meter(fraction: Double(c.allocated) / Double(most), height: 4)
                    }
                }
                .accessibilityElement(children: .combine).help(c.path)
            }
        }
    }

    @ViewBuilder private func copyTargets(_ s: FolderSummary) -> some View {
        let src = VolumeInspector.volume(for: info.paths[0], in: model.volumes)
        let list = model.volumes.filter { $0.isCopyTarget && $0.id != src?.id }
        if let src, !list.isEmpty {
            VStack(spacing: 8) {
                ForEach(list) { v in
                    HStack(spacing: 10) {
                        Image(systemName: volumeSymbol(v)).foregroundStyle(Color.accentColor).frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Copy to \(v.name)").lineLimit(1)
                            Text(estimate(s, src, v)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .font(.callout)
                        Spacer()
                        Button("Copy") {
                            close(); model.copyNow(info.paths, to: v.path)
                        }.disabled(s.finished && s.logical > v.available)
                    }
                }
            }
            .padding(12).background(Color.cardFill, in: .rect(cornerRadius: 14, style: .continuous))
        }
    }
    private func estimate(_ s: FolderSummary, _ a: VolumeInfo, _ b: VolumeInfo) -> String {
        guard s.finished else { return String(localized: "Calculating…") }
        if s.logical > b.available { return String(localized: "Not enough space, only \(Fmt.bytes(b.available)) available") }
        let e = SpeedModel.estimate(
            s.histogram, from: model.benchmarks.profile(a), to: model.benchmarks.profile(b), sameDisk: a.sharesDisk(with: b))
        return Fmt.estimate(e)
    }
}

private struct KindBar: View {
    let kinds: [Int64]
    var body: some View {
        let total = max(1, kinds.reduce(0, +))
        let list = KindShare.merged(KindShare.all(kinds), of: total)
        VStack(alignment: .leading, spacing: 10) {
            SegmentBar(shares: list, total: total, height: 12)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], alignment: .leading, spacing: 5) {
                ForEach(list) { KindLabel(share: $0, showsBytes: true) }
            }
            .font(.caption)
        }
    }
}
