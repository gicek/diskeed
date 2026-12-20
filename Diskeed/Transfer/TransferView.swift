import DiskeedCore
import SwiftUI

struct TransferView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model
        let t = model.transfer
        Group {
            switch model.transferTab {
            case .finder: FinderCopiesView()
            case .own: if let s = t.status { RunningView(status: s) } else { SetupView() }
            case .verify: VerifyView()
            }
        }
        .navigationTitle("Transfer")
        .navigationSubtitle(subtitle(t))
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Content", selection: $m.transferTab) { ForEach(TransferTab.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).fixedSize()
            }
            if model.transferTab == .verify { VerifyToolbar(verify: model.verify) }
            if model.transferTab == .own, let s = t.status {
                if s.isActive {
                    ToolbarItemGroup {
                        if s.phase != .flushing {
                            Button(s.paused ? "Resume" : "Pause", systemImage: s.paused ? "play.fill" : "pause.fill") { t.togglePause() }
                                .help(s.paused ? "Resume" : "Pause")
                        }
                        Button("Cancel", systemImage: "xmark") { t.cancel() }.help("Cancel the transfer")
                    }
                } else {
                    ToolbarItemGroup {
                        if let d = t.destination {
                            Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.open(d) }.help("Show in Finder")
                        }
                        if s.phase == .finished, let disk = model.volumes.first(where: { $0.id == t.plan?.targetVolume?.id && $0.canEject })
                        {
                            Button("Eject", systemImage: "eject") { model.eject(disk) }.help("Eject “\(disk.name)”")
                        }
                        let exports = t.exports.available
                        if exports.count > 1 {
                            Menu("Save Checksums…", systemImage: "square.and.arrow.down") {
                                ForEach(Array(exports.enumerated()), id: \.element.id) { index, item in
                                    Button {
                                        t.saveChecksums(item)
                                    } label: {
                                        Text(verbatim: "\(index + 1). \(item.source.lastPathComponent) → \(item.destination.path)")
                                    }
                                }
                            }
                        } else if let item = exports.first {
                            Button("Save Checksums…", systemImage: "square.and.arrow.down") { t.saveChecksums(item) }
                                .help("Save the SHA-256 checksums of the copied files as a list")
                        }
                        if t.canVerifyLater {
                            Button("Verify", systemImage: "checkmark.shield") { model.verifyCopies() }
                                .help("Read the copies again and compare them with the originals")
                        }
                        if s.phase != .finished || !s.failures.isEmpty {
                            Button("Retry", systemImage: "arrow.clockwise") { t.retry() }.help(
                                t.policy == .overwrite ? "Retry and copy all files again" : "Retry and skip finished files")
                        }
                    }
                    ToolbarGap()
                    ToolbarItem {
                        Button("New Transfer", systemImage: "plus") { t.reset() }.labelStyle(.titleAndIcon).glassButton(prominent: true)
                    }
                }
            }
        }
    }

    private func subtitle(_ t: TransferModel) -> String {
        if model.transferTab == .finder { return String(localized: "Analyzes copies made in Finder") }
        if model.transferTab == .verify { return String(localized: "Compares copies with their originals") }
        guard let s = t.status else { return String(localized: "Copies files and analyzes the speed") }
        guard let p = t.plan else { return s.phase.title }
        return "\(p.sourceVolume?.name ?? "") → \(p.targetVolume?.name ?? "")"
    }
}

/// Copies from the Finder menu that wait for their turn.
private struct QueueCard: View {
    let transfer: TransferModel
    var body: some View {
        if !transfer.queue.isEmpty {
            PageSection("Waiting", detail: String(localized: "\(transfer.queue.count) transfers")) {
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(transfer.queue.prefix(5).enumerated()), id: \.offset) { _, r in
                            HStack {
                                Text(title(r)).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 16)
                                Text(verbatim: "→ \(((r.destination ?? "") as NSString).lastPathComponent)").foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        HStack {
                            (transfer.isQueueHalted
                                ? Text("Paused, because the last transfer did not finish without errors")
                                : Text("Starts when the current transfer is finished")).font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Button("Clear") { transfer.clearQueue() }
                            // Stays in place, so that the row does not change its height.
                            Button("Resume") { transfer.startNext() }.opacity(transfer.isQueueHalted ? 1 : 0)
                                .disabled(!transfer.isQueueHalted).accessibilityHidden(!transfer.isQueueHalted)
                        }
                    }
                }
            }
        }
    }

    private func title(_ r: CopyRequest) -> String {
        let name = (r.sources[0] as NSString).lastPathComponent
        return r.sources.count > 1 ? String(localized: "“\(name)” and \(r.sources.count - 1) more items") : name
    }
}

// MARK: - Setup

private struct SetupView: View {
    @Environment(AppModel.self) private var model
    @State private var targeted = false

    var body: some View {
        @Bindable var t = model.transfer
        Page(maxWidth: 900) {
            QueueCard(transfer: t)
            HStack(spacing: 14) {
                source(t)
                Image(systemName: "arrow.right").font(.title2.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                destination(t)
            }
            .fixedSize(horizontal: false, vertical: true)
            if let p = t.plan {
                ForEach(p.problems, id: \.self) {
                    FindingList(findings: [Finding(.critical, String(localized: "The transfer cannot start"), $0)])
                }
                if !p.warnings.isEmpty {
                    Card {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(p.warnings, id: \.self) { FindingRow(finding: Finding(.warning, String(localized: "Please note"), $0)) }
                        }
                    }
                }
                if let v = p.targetVolume, let f = Diagnosis.format(p, target: model.benchmarks.profile(v)) {
                    FindingList(findings: [f])
                }
                if !p.canClone, let e = t.estimate, p.totalBytes > 0 {
                    PageSection("How File Sizes Affect the Speed") {
                        Card(padding: 20) { StructureChart(histogram: p.histogram, seconds: e.bucketSeconds, predicted: true) }
                    }
                }
            }
            PageSection("Options") {
                Card(padding: 0) {
                    VStack(spacing: 0) {
                        HStack {
                            Text("Files with the same name"); Spacer()
                            Picker("Files with the same name", selection: $t.policy) {
                                ForEach(ConflictPolicy.allCases, id: \.self) { Text($0.title).tag($0) }
                            }.labelsHidden().fixedSize()
                        }
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        Divider().padding(.horizontal, 18)
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Verify after copying")
                                Text("Reads the copied files again and compares SHA-256 values. Takes longer.").font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("Verify after copying", isOn: $t.verify).labelsHidden().toggleStyle(.switch)
                        }
                        .padding(.horizontal, 18).padding(.vertical, 10)
                    }
                }
            }
        }
        .bottomBar { if t.isPlanning || t.plan != nil { startBar(t) } }
        .dropDestination(for: URL.self) { urls, _ in
            t.add(urls); return true
        } isTargeted: {
            targeted = $0
        }
    }

    private func source(_ t: TransferModel) -> some View {
        Well(highlighted: targeted) {
            if t.sources.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "square.and.arrow.down").font(.system(size: 34, weight: .light)).foregroundStyle(Color.accentColor)
                    Text("Drop files or folders here").font(.headline)
                    Button("Choose…") { t.pickSources() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Source").font(.headline); Spacer()
                        Button("Add", systemImage: "plus") { t.pickSources() }.labelStyle(.iconOnly).buttonStyle(.borderless).help(
                            "Add files")
                    }
                    ForEach(t.sources.prefix(6), id: \.self) { u in
                        FileRow(url: u) {
                            Button {
                                t.remove(u)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .buttonStyle(.plain).foregroundStyle(.tertiary).accessibilityLabel("Remove \(u.lastPathComponent)")
                        }
                    }
                    if t.sources.count > 6 { Text("\(t.sources.count - 6) more").font(.callout).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private func destination(_ t: TransferModel) -> some View {
        Well {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Destination").font(.headline); Spacer()
                }
                let quick = model.volumes.filter(\.isCopyTarget)
                if let d = t.destination, !quick.contains(where: { $0.path == d.path }) {
                    FileRow(url: d) { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                }
                ForEach(quick) { v in
                    Button {
                        t.destination = URL(fileURLWithPath: v.path); t.replan()
                    } label: {
                        HStack(spacing: 10) {
                            VolumeIcon(volume: v, size: 32)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(v.name).lineLimit(1)
                                Text("\(Fmt.bytes(v.available)) available").font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            let on = t.destination?.path == v.path
                            Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(
                                on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    t.pickDestination()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.badge.plus").font(.title3).foregroundStyle(Color.accentColor).frame(width: 32, height: 32)
                        Text("Choose Another Folder…"); Spacer()
                        Image(systemName: "chevron.right").font(.callout).foregroundStyle(.tertiary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func startBar(_ t: TransferModel) -> some View {
        HStack(spacing: 14) {
            if t.isPlanning {
                ProgressView().controlSize(.small); Text("Analyzing files…").foregroundStyle(.secondary); Spacer()
            } else if let p = t.plan {
                VStack(alignment: .leading, spacing: 1) {
                    Text(headline(p, t.estimate, verify: t.verify)).font(.headline)
                    Text(detail(p, t.estimate)).font(.callout).foregroundStyle(.secondary)
                }
                .monospacedDigit().lineLimit(1)
                Spacer()
                Button {
                    t.start()
                } label: {
                    Text("Start Copying").padding(.horizontal, 10)
                }
                .glassButton(prominent: true).controlSize(.extraLarge).keyboardShortcut(.defaultAction).disabled(!p.isReady)
            }
        }
        .padding(.leading, 22).padding(.trailing, 12).padding(.vertical, 12).frame(minHeight: 56)
        .glassCapsule().frame(maxWidth: 844).padding(.horizontal, 28).padding(.bottom, 16)
    }
    private func headline(_ p: CopyPlan, _ e: TransferEstimate?, verify: Bool) -> String {
        if p.canClone { return verify ? String(localized: "Ready") : String(localized: "Almost instant") }
        return e.map(Fmt.estimate) ?? String(localized: "Ready")
    }
    private func detail(_ p: CopyPlan, _ e: TransferEstimate?) -> String {
        var parts = [String(localized: "\(p.files.count) files"), Fmt.bytes(p.totalBytes)]
        if p.canClone {
            parts.append(String(localized: "cloned on the same APFS volume"))
        } else if let e, e.expectedRate > 0 {
            parts.append(String(localized: "expected average \(Fmt.rate(e.expectedRate))"))
        }
        if p.conflicts > 0 { parts.append(String(localized: "\(p.conflicts) with the same name")) }
        if p.systemFilesLeftOut > 0 { parts.append(String(localized: "\(p.systemFilesLeftOut) system files left out")) }
        return Fmt.list(parts)
    }
}

/// One side of a transfer or a verification. It is highlighted while files are dragged over the page.
struct Well<Content: View>: View {
    var highlighted = false
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(18).frame(maxWidth: .infinity, minHeight: 210, maxHeight: .infinity, alignment: .top)
            .background(
                highlighted ? AnyShapeStyle(Color.accentColor.opacity(0.12)) : AnyShapeStyle(Color.cardFill),
                in: .rect(cornerRadius: 22, style: .continuous)
            )
            .overlay {
                if highlighted { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2) }
            }
    }
}

struct FileRow<Trailing: View>: View {
    let url: URL
    @ViewBuilder let trailing: Trailing
    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: FileIcons.icon(url.path)).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(url.deletingLastPathComponent().path).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            trailing
        }
    }
}

private struct RunningView: View {
    @Environment(AppModel.self) private var model
    let status: TransferStatus

    var body: some View {
        let t = model.transfer, s = status, cloned = s.isCloneOnly
        Page(maxWidth: 900) {
            Card(padding: 24) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .lastTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            PhaseLabel(
                                title: s.paused ? String(localized: "Paused") : s.phase.title, symbol: phaseSymbol, color: phaseColor)
                            Headline {
                                if cloned, !s.isActive {
                                    Text("\(s.cloned) files cloned").font(.largeTitle.weight(.semibold))
                                } else {
                                    BigRate(value: s.isActive ? s.rate : s.averageRate, size: 56)
                                }
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            if s.isActive {
                                Text(Fmt.percent(t.fraction)).font(.title.weight(.semibold)).monospacedDigit()
                                Text(t.remaining.map { String(localized: "about \(Fmt.duration($0)) left") } ?? " ").foregroundStyle(
                                    .secondary
                                ).monospacedDigit()
                            } else if !cloned {
                                Text("Average Speed").foregroundStyle(.secondary)
                            }
                        }
                    }
                    Meter(fraction: t.fraction, color: phaseColor, height: 10)
                    HStack {
                        Text(fileLine(s)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 20)
                        if s.phase == .copying, t.expectedNow > 0 {
                            Text("Reasonable right now: about \(Fmt.rate(t.expectedNow))").fixedSize()
                        }
                    }
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    Divider()
                    HStack {
                        Stat(label: "Data", value: Fmt.bytes(s.bytesDone), note: String(localized: "of \(Fmt.bytes(s.bytesTotal))"))
                        Stat(
                            label: "Files", value: Fmt.count(s.filesDone),
                            note: Fmt.list(
                                [String(localized: "of \(Fmt.count(s.filesTotal))")]
                                    + (s.skipped > 0 ? [String(localized: "\(s.skipped) skipped")] : [])))
                        Stat(
                            label: "Copy Time", value: Fmt.duration(s.copyElapsed),
                            // A clone takes no time, so nothing was expected of it. The line stays, which keeps the row in place.
                            note: cloned ? " " : t.estimate.map { String(localized: "Expected: \(Fmt.duration($0.seconds))") })
                        Stat(
                            label: "Verification",
                            value: verification(s, on: t.isVerified),
                            note: s.failures.isEmpty ? String(localized: "No errors") : String(localized: "\(s.failures.count) failed"))
                    }
                }
            }
            QueueCard(transfer: t)
            if let f = s.fatal {
                FindingList(findings: [
                    Finding(
                        .critical, String(localized: "The transfer was interrupted"),
                        f + "\n" + String(localized: "Files that are already copied are kept. Retry skips them."))
                ])
            }
            if s.samples.count > 2 {
                PageSection(
                    "Speed over Time", detail: ceiling.map { String(localized: "\($0.title): theoretical limit \(Fmt.rate($0.ceiling))") }
                ) { Card { SpeedChart(samples: s.samples, estimate: t.estimate) } }
            }
            if !t.findings.isEmpty { PageSection("Speed Diagnosis") { FindingList(findings: t.findings) } }
            if !s.isActive, !cloned, let p = t.plan, s.bucketSeconds.reduce(0, +) > 0, s.skipped == 0 {
                PageSection("How File Sizes Affect the Speed") {
                    Card(padding: 20) { StructureChart(histogram: p.histogram, seconds: s.bucketSeconds, predicted: false) }
                }
            }
            // Below everything else, because the list grows during the copy and must not push the charts down.
            if !s.failures.isEmpty {
                PageSection("\(s.failures.count) files failed") {
                    Card {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(s.failures.prefix(50).enumerated()), id: \.offset) {
                                Text($0.element).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            if s.failures.count > 50 { Text("\(s.failures.count - 50) more").font(.callout).foregroundStyle(.tertiary) }
                        }
                    }
                }
            }
            if s.metadataWarnings > 0, !s.isActive {
                FindingList(findings: [
                    Finding(
                        .info, String(localized: "Some metadata was not kept"),
                        String(
                            localized:
                                "The destination does not support the permissions or extended attributes of \(s.metadataWarnings) items. The content of the files is complete."
                        ))
                ])
            }
        }
    }

    /// What the copy waits for while no data moves, otherwise the current file.
    private func fileLine(_ s: TransferStatus) -> String {
        if let w = s.wait { return w.text }
        if !s.currentFile.isEmpty { return s.currentFile }
        return s.isActive ? " " : String(localized: "All done")
    }

    private func verification(_ s: TransferStatus, on: Bool) -> String {
        guard on else { return String(localized: "Off") }
        if s.verified > 0 { return String(localized: "\(s.verified) identical") }
        if s.isActive { return String(localized: "Waiting") }
        // Nothing was written, for example because every file was already there.
        return s.phase == .finished ? String(localized: "Not needed") : "—"
    }

    private var phaseColor: Color {
        switch status.phase {
        case .finished: status.failures.isEmpty ? .green : .orange
        case .failed: .red
        case .cancelled: .secondary
        default: .accentColor
        }
    }
    private var phaseSymbol: String {
        switch status.phase {
        case .finished: status.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .cancelled: "slash.circle"
        case .verifying: "checkmark.shield"
        default: status.paused ? "pause.circle.fill" : "arrow.right.circle.fill"
        }
    }
    private var ceiling: LinkInfo? { LinkInfo.slowest(model.transfer.plan?.sourceVolume, model.transfer.plan?.targetVolume) }
}
