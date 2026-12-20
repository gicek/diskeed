import DiskeedCore
import SwiftUI

/// The Verify tab of the Transfer page: the choice of both sides, then the progress and the result.
struct VerifyView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let s = model.verify.status { VerifyResultView(status: s) } else { VerifySetupView() }
    }
}

struct VerifyToolbar: ToolbarContent {
    let verify: VerifyModel

    var body: some ToolbarContent {
        if let s = verify.status {
            if s.isActive {
                ToolbarItem { Button("Cancel", systemImage: "xmark") { verify.cancel() }.help("Cancel the verification") }
            } else {
                if verify.hasChecksums {
                    ToolbarItem {
                        Button("Save Checksums…", systemImage: "square.and.arrow.down") { verify.saveChecksums() }
                            .help("Save the SHA-256 checksums of the originals as a list")
                    }
                    ToolbarGap()
                }
                ToolbarItem {
                    Button("New Verification", systemImage: "plus") { verify.reset() }.labelStyle(.titleAndIcon).glassButton(
                        prominent: true)
                }
            }
        }
    }
}

private struct VerifySetupView: View {
    @Environment(AppModel.self) private var model
    @State private var targeted = false

    var body: some View {
        let v = model.verify
        Page(maxWidth: 900) {
            HStack(spacing: 14) {
                originals(v)
                Image(systemName: "equal").font(.title2.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                copies(v)
            }
            .fixedSize(horizontal: false, vertical: true)
            Text(
                "Reads both sides completely and compares their SHA-256 checksums. Nothing is changed. Files that only the folder of the copies holds are not looked at."
            )
            .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 4)
        }
        .bottomBar { if !v.originals.isEmpty { startBar(v) } }
        .dropDestination(for: URL.self) { urls, _ in
            v.add(urls); return true
        } isTargeted: {
            targeted = $0
        }
    }

    private func originals(_ v: VerifyModel) -> some View {
        Well(highlighted: targeted) {
            if v.originals.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.shield").font(.system(size: 34, weight: .light)).foregroundStyle(Color.accentColor)
                    Text("Drop the originals here").font(.headline)
                    Text("Or a list of checksums (.sha256)").font(.callout).foregroundStyle(.secondary)
                    Button("Choose…") { v.pickOriginals() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(v.list == nil ? "Originals" : "List of Checksums").font(.headline); Spacer()
                        Button("Add", systemImage: "plus") { v.pickOriginals() }.labelStyle(.iconOnly).buttonStyle(.borderless).help(
                            "Add files")
                    }
                    ForEach(v.originals.prefix(6), id: \.self) { u in
                        FileRow(url: u) {
                            Button {
                                v.remove(u)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .buttonStyle(.plain).foregroundStyle(.tertiary).accessibilityLabel("Remove \(u.lastPathComponent)")
                        }
                    }
                    if v.originals.count > 6 { Text("\(v.originals.count - 6) more").font(.callout).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private func copies(_ v: VerifyModel) -> some View {
        Well {
            VStack(alignment: .leading, spacing: 12) {
                Text(v.list == nil ? "Folder with the Copies" : "Folder with the Files").font(.headline)
                if let f = v.folder {
                    FileRow(url: f) { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                }
                Button {
                    v.pickFolder()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.badge.plus").font(.title3).foregroundStyle(Color.accentColor).frame(width: 32, height: 32)
                        Text(v.folder == nil ? "Choose a Folder…" : "Choose Another Folder…"); Spacer()
                        Image(systemName: "chevron.right").font(.callout).foregroundStyle(.tertiary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                Text(
                    v.list == nil
                        ? "The folder that holds the copies under the names of the originals, such as the destination of a transfer."
                        : "The folder that the paths in the list start from."
                )
                .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func startBar(_ v: VerifyModel) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text(v.list == nil ? "\(v.originals.count) items" : "List of Checksums").font(.headline)
                Text(v.folder == nil ? "Choose the folder to compare with" : "Ready").font(.callout).foregroundStyle(.secondary)
            }
            .monospacedDigit().lineLimit(1)
            Spacer()
            if v.list == nil {
                Button {
                    v.createChecksums()
                } label: {
                    Text("Save Checksums…").padding(.horizontal, 6)
                }
                .glassButton().controlSize(.extraLarge).help("Create a list of the SHA-256 checksums of the originals")
            }
            Button {
                v.start()
            } label: {
                Text("Compare").padding(.horizontal, 10)
            }
            .glassButton(prominent: true).controlSize(.extraLarge).keyboardShortcut(.defaultAction).disabled(!v.canStart)
        }
        .padding(.leading, 22).padding(.trailing, 12).padding(.vertical, 12).frame(minHeight: 56)
        .glassCapsule().frame(maxWidth: 844).padding(.horizontal, 28).padding(.bottom, 16)
    }
}

private struct VerifyResultView: View {
    @Environment(AppModel.self) private var model
    let status: VerifyStatus

    var body: some View {
        let v = model.verify, s = status
        Page(maxWidth: 900) {
            Card(padding: 24) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .lastTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            PhaseLabel(title: s.phase.title, symbol: symbol, color: color)
                            Headline {
                                if s.isActive {
                                    BigRate(value: s.rate, size: 56)
                                } else {
                                    Text(headline(v.mode)).font(.largeTitle.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.6)
                                }
                            }
                        }
                        Spacer()
                        if s.isActive { Text(Fmt.percent(s.fraction)).font(.title.weight(.semibold)).monospacedDigit() }
                    }
                    Meter(fraction: s.isActive ? s.fraction : s.phase == .finished ? 1 : s.fraction, color: color, height: 10)
                    Divider()
                    HStack {
                        Stat(label: "Data", value: Fmt.bytes(s.bytesDone), note: String(localized: "of \(Fmt.bytes(s.bytesTotal))"))
                        Stat(
                            label: "Files", value: Fmt.count(s.filesDone),
                            note: Fmt.list(
                                [String(localized: "of \(Fmt.count(s.filesTotal))")]
                                    + (s.skipped > 0 ? [String(localized: "\(s.skipped) left out")] : [])))
                        Stat(label: "Time", value: Fmt.duration(s.elapsed), note: average(s))
                        if case .save = v.mode {
                            Stat(
                                label: "Unreadable", value: Fmt.count(s.unreadable),
                                note: s.unreadable == 0 ? String(localized: "No errors") : nil)
                        } else {
                            Stat(
                                label: "Identical", value: Fmt.count(s.identical),
                                note: s.problemCount == 0
                                    ? String(localized: "No differences")
                                    : Fmt.list(
                                        [
                                            s.different > 0 ? String(localized: "\(s.different) different") : nil,
                                            s.missing > 0 ? String(localized: "\(s.missing) missing") : nil,
                                            s.unreadable > 0 ? String(localized: "\(s.unreadable) unreadable") : nil,
                                        ].compactMap { $0 }))
                        }
                    }
                }
            }
            if let f = s.fatal {
                FindingList(findings: [Finding(.critical, String(localized: "The verification could not run"), f)])
            }
            if let e = v.saveError {
                FindingList(findings: [Finding(.critical, String(localized: "The list could not be saved"), e)])
            }
            // Below everything else, because the list grows while files are read.
            if !s.problems.isEmpty {
                PageSection("\(s.problemCount) files with problems") {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(s.problems.prefix(100)) { p in
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Text(title(p.kind)).font(.callout.weight(.medium)).foregroundStyle(
                                        p.kind == .unreadable ? .orange : .red
                                    )
                                    .frame(width: 96, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(p.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                        if let d = p.detail { Text(d).font(.callout).foregroundStyle(.secondary).monospacedDigit() }
                                    }
                                }
                            }
                            if s.problemCount > 100 { Text("\(s.problemCount - 100) more").font(.callout).foregroundStyle(.tertiary) }
                        }
                    }
                }
            }
        }
    }

    private func average(_ s: VerifyStatus) -> String? {
        // A space keeps the height of the row while files are read.
        s.isActive || s.elapsed <= 0 || s.bytesDone == 0 ? " " : String(localized: "Average: \(Fmt.rate(Double(s.bytesDone) / s.elapsed))")
    }

    private func title(_ kind: VerifyStatus.Problem.Kind) -> String {
        switch kind {
        case .different: String(localized: "Different")
        case .missing: String(localized: "Missing")
        case .unreadable: String(localized: "Unreadable")
        }
    }

    private func headline(_ mode: VerifyModel.Mode) -> String {
        let s = status
        switch s.phase {
        case .cancelled: return String(localized: "Not all files were read")
        case .failed: return String(localized: "Nothing was verified")
        default: break
        }
        if case .save = mode {
            let count = s.filesDone - s.unreadable - s.skipped
            return String(localized: "Checksums of \(count) files saved")
        }
        if s.problemCount > 0 { return String(localized: "\(s.problemCount) files do not match") }
        return s.identical > 0 ? String(localized: "All \(s.identical) files are identical") : String(localized: "No files to compare")
    }

    private var isClean: Bool { status.phase == .finished && status.problemCount == 0 }
    private var color: Color {
        switch status.phase {
        case .finished: isClean ? .green : .red
        case .failed: .red
        case .cancelled: .secondary
        default: .accentColor
        }
    }
    private var symbol: String {
        switch status.phase {
        case .finished: isClean ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
        case .failed: "xmark.circle.fill"
        case .cancelled: "slash.circle"
        default: "checkmark.shield"
        }
    }
}
