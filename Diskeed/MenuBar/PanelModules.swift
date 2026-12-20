import DiskeedCore
import SwiftUI

/// Sizes of the menu bar panel. Every module has a fixed height for its kind and size, so that changing data does not
/// move the panel. Only lists of disks grow with what is connected.
enum PanelMetrics {
    static let width: CGFloat = 380, inset: CGFloat = 12, gap: CGFloat = 8
    static let half = (width - 2 * inset - gap) / 2
    static let small: CGFloat = 84
    /// The bar with the buttons below the modules.
    static let footer: CGFloat = 52
}

/// Brings the main window to the front, after an action has chosen what it shows.
@MainActor func showMainWindow() {
    AppModel.shared.openMain?()
    NSApp.activate()
}

/// The modules in rows: two small ones share a row, a wide one has its own.
struct PanelGrid<Cell: View>: View {
    let layout: PanelLayout
    @ViewBuilder let cell: (PanelModule) -> Cell

    var body: some View {
        VStack(spacing: PanelMetrics.gap) {
            ForEach(layout.rows, id: \.first!.id) { row in
                HStack(alignment: .top, spacing: PanelMetrics.gap) {
                    ForEach(row) { m in cell(m).frame(width: m.size == .small ? PanelMetrics.half : nil) }
                    if row.count == 1, row[0].size == .small { Color.clear.frame(width: PanelMetrics.half, height: 1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct PanelModuleView: View {
    let module: PanelModule
    var body: some View {
        Group {
            switch module.kind {
            case .throughput: ThroughputModule(module: module)
            case .disk: DiskModule(module: module)
            case .disks: DisksModule()
            case .apps: AppsModule(module: module)
            case .transfers: TransfersModule()
            case .recentCopies: RecentCopiesModule()
            case .attention: AttentionModule(module: module)
            case .connection: ConnectionModule(module: module)
            case .network: NetworkModule(module: module)
            case .ports: PortsModule(module: module)
            case .content: ContentModule(module: module)
            case .benchmark: BenchmarkModule(module: module)
            case .eject: EjectModule(module: module)
            case .shortcuts: ShortcutsModule(module: module)
            }
        }
        .buttonStyle(.borderless)
    }
}

// MARK: Parts

/// The background of a module. A height of nil lets a list decide.
struct ModuleCard<Content: View>: View {
    var height: CGFloat?
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(10).frame(maxWidth: .infinity, alignment: .topLeading).frame(height: height, alignment: .topLeading)
            .background(Color.cardFill, in: .rect(cornerRadius: 12, style: .continuous))
            .contentShape(.rect(cornerRadius: 12))
    }
}

/// The title of a module, with an optional value on the right.
private struct ModuleHeader: View {
    let title: String, symbol: String
    var detail: String?
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).frame(width: 14).accessibilityHidden(true)
            Text(title).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            if let detail { Text(detail).monospacedDigit().lineLimit(1).fixedSize() }
        }
        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
    }
}

/// A read or write value with its color and label.
private struct RateValue: View {
    let label: LocalizedStringKey, name: LocalizedStringKey, value: String, color: Color
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value).font(.callout.weight(.semibold)).monospacedDigit().lineLimit(1)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue(value)
    }
}

/// Read and write speed in one line of small text.
private struct MiniRates: View {
    let rate: DiskRate
    var body: some View {
        HStack(spacing: 10) {
            item(rate.read, .read, "Read speed"); item(rate.write, .write, "Write speed")
        }
        .font(.caption).foregroundStyle(.secondary)
    }
    private func item(_ v: Double, _ c: Color, _ name: LocalizedStringKey) -> some View {
        HStack(spacing: 4) {
            Circle().fill(c).frame(width: 6, height: 6)
            Text(Fmt.rate(v)).monospacedDigit().lineLimit(1).fixedSize()
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue(Fmt.rate(v))
    }
}

/// The text of a module that has nothing to show, centered in its space.
private struct ModuleNote: View {
    let text: String; var symbol: String?
    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(text).lineLimit(2).multilineTextAlignment(.center)
        }
        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The title of a module that follows a volume, also while the volume is away.
private func volumeTitle(_ m: PanelModule, _ v: VolumeInfo?) -> String { v?.name ?? m.volumeName ?? m.kind.automaticTitle }

private func missingText(_ m: PanelModule) -> String {
    if m.volume != nil { return String(localized: "Not connected") }
    return m.kind.target == .networkVolume
        ? String(localized: "No network volume connected") : String(localized: "No external disk connected")
}

// MARK: Activity

/// Small: the current speeds. Wide: the speeds next to a chart of the last minute.
private struct ThroughputModule: View {
    @Environment(AppModel.self) private var model
    let module: PanelModule
    var body: some View {
        let r = model.menuBarRate
        ModuleCard(height: module.size == .small ? PanelMetrics.small : 112) {
            VStack(alignment: .leading, spacing: 6) {
                ModuleHeader(title: String(localized: "All Disks"), symbol: module.kind.symbol)
                if module.size == .small {
                    rates(r).frame(maxHeight: .infinity)
                } else {
                    HStack(spacing: 12) {
                        rates(r).frame(width: 118)
                        LiveChart(points: model.totalHistory).frame(maxHeight: .infinity)
                    }
                }
            }
        }
        .onTapGesture {
            model.page = .section(.overview); showMainWindow()
        }
        .help("Show the overview")
    }
    private func rates(_ r: DiskRate) -> some View {
        VStack(spacing: 6) {
            RateValue(label: "R", name: "Read speed", value: Fmt.rate(r.read), color: .read)
            RateValue(label: "W", name: "Write speed", value: Fmt.rate(r.write), color: .write)
        }
    }
}

/// Small: free space with a bar and the speeds. Wide: the content of the space as well, and Eject.
private struct DiskModule: View {
    @Environment(AppModel.self) private var model
    let module: PanelModule
    var body: some View {
        let v = module.volume(in: model.volumes)
        ModuleCard(height: module.size == .small ? PanelMetrics.small : 100) {
            if let v {
                if module.size == .small { small(v) } else { wide(v) }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ModuleHeader(title: volumeTitle(module, nil), symbol: "externaldrive")
                    ModuleNote(text: missingText(module))
                }
            }
        }
        .onTapGesture { if let v { model.showVolume(v.id) } }
    }

    private func small(_ v: VolumeInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ModuleHeader(title: v.name, symbol: volumeSymbol(v))
            Text("\(Fmt.bytes(v.available)) available").font(.callout.weight(.semibold)).monospacedDigit().lineLimit(1)
                .minimumScaleFactor(0.8).foregroundStyle(v.isNearlyFull ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
            Meter(fraction: v.usedFraction, color: v.capacityColor, height: 5)
            if v.kind == .network {
                Text("\(Fmt.percent(v.usedFraction)) used").font(.caption).foregroundStyle(.secondary)
            } else {
                MiniRates(rate: model.rate(v) ?? DiskRate())
            }
        }
    }

    private func wide(_ v: VolumeInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label(v.name, systemImage: volumeSymbol(v)).font(.callout.weight(.medium)).lineLimit(1)
                Spacer()
                Text("\(Fmt.bytes(v.available)) available").font(.callout).monospacedDigit()
                    .foregroundStyle(v.isNearlyFull ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                if v.canEject {
                    Button("Eject", systemImage: "eject") { model.eject(v) }.labelStyle(.iconOnly).help("Eject the disk")
                }
            }
            StorageBar(volume: v, height: 7)
            if v.kind != .network { RateLine(rate: model.rate(v) ?? DiskRate(), column: 110) }
        }
    }
}

/// Every mounted disk, as the panel showed them before it could be arranged.
private struct DisksModule: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ModuleCard {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(model.volumes) { v in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(v.name, systemImage: volumeSymbol(v)).font(.callout.weight(.medium)).lineLimit(1)
                            Spacer()
                            Text("\(Fmt.bytes(v.available)) available").font(.callout).monospacedDigit()
                                .foregroundStyle(v.isNearlyFull ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        }
                        StorageBar(volume: v, height: 7)
                        if v.kind != .network { RateLine(rate: model.rate(v) ?? DiskRate(), column: 110) }
                    }
                    .contentShape(.rect).onTapGesture { model.showVolume(v.id) }
                    .contextMenu { VolumeActions(volume: v) }
                }
            }
        }
    }
}

private struct AppsModule: View {
    let module: PanelModule
    var body: some View {
        ModuleCard {
            VStack(alignment: .leading, spacing: 8) {
                ModuleHeader(title: module.kind.title, symbol: module.kind.symbol)
                ProcessList(rows: module.rowCount, spacing: 8, column: 92)
            }
        }
    }
}

// MARK: Copies

/// The own transfer and the Finder copies. Without any, a line of the same height as a copy says so.
private struct TransfersModule: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let own = model.transfer.status.flatMap { $0.isActive ? $0 : nil }
        ModuleCard {
            VStack(alignment: .leading, spacing: 10) {
                ModuleHeader(title: PanelModule.Kind.transfers.title, symbol: PanelModule.Kind.transfers.symbol)
                if let own {
                    OwnTransferRow(status: own).contentShape(.rect).onTapGesture {
                        model.showTransfer(.own); showMainWindow()
                    }
                }
                ForEach(model.finder.active) { r in
                    FinderCopyRow(record: r).contentShape(.rect).onTapGesture {
                        model.showTransfer(.finder); showMainWindow()
                    }
                }
                if own == nil, model.finder.active.isEmpty {
                    ModuleNote(text: String(localized: "No copies in progress"), symbol: "checkmark.circle").frame(height: 36)
                }
            }
        }
    }
}

/// A transfer of Diskeed, laid out like a Finder copy, with a button to pause it.
private struct OwnTransferRow: View {
    @Environment(AppModel.self) private var model
    let status: TransferStatus
    var body: some View {
        let t = model.transfer
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(status.paused ? String(localized: "Paused") : status.phase.title).font(.callout.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 12)
                    Text(Fmt.rate(status.rate)).font(.callout.weight(.medium)).monospacedDigit().fixedSize()
                }
                Meter(fraction: t.fraction, height: 6)
                HStack {
                    Text(verbatim: status.wait?.text ?? t.destination.map { "→ \($0.lastPathComponent)" } ?? "").lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 12)
                    Text(progress(t)).monospacedDigit().fixedSize()
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Button(status.paused ? "Resume" : "Pause", systemImage: status.paused ? "play.fill" : "pause.fill") { t.togglePause() }
                .labelStyle(.iconOnly).help(status.paused ? "Resume" : "Pause")
        }
        .accessibilityElement(children: .combine)
    }
    private func progress(_ t: TransferModel) -> String {
        let p = Fmt.percent(t.fraction)
        return t.remaining.map { Fmt.list([p, String(localized: "about \(Fmt.duration($0)) left")]) } ?? p
    }
}

/// The last three Finder copies. Their places stay, also when there are fewer.
private struct RecentCopiesModule: View {
    @Environment(AppModel.self) private var model
    private static let rows = 3, rowHeight: CGFloat = 32, spacing: CGFloat = 8
    var body: some View {
        let list = Array(model.finder.history.prefix(Self.rows))
        ModuleCard {
            VStack(alignment: .leading, spacing: Self.spacing) {
                ModuleHeader(title: PanelModule.Kind.recentCopies.title, symbol: PanelModule.Kind.recentCopies.symbol)
                ZStack(alignment: .top) {
                    Color.clear
                    if list.isEmpty {
                        ModuleNote(text: String(localized: "Copies made in Finder appear here."))
                    } else {
                        VStack(alignment: .leading, spacing: Self.spacing) {
                            ForEach(list) { r in row(r).frame(height: Self.rowHeight) }
                        }
                    }
                }
                .frame(height: CGFloat(Self.rows) * Self.rowHeight + CGFloat(Self.rows - 1) * Self.spacing)
            }
        }
    }

    private func row(_ r: FinderRecord) -> some View {
        let c = r.copy, finished = c.state == .finished
        let warns = r.findings.contains { $0.level.rawValue >= Finding.Level.warning.rawValue }
        return HStack(spacing: 8) {
            Image(systemName: finished ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(finished ? .green : .orange)
                .help(c.state.title).accessibilityLabel(c.state.title)
            VStack(alignment: .leading, spacing: 1) {
                Text(c.title).font(.callout).lineLimit(1).truncationMode(.middle)
                Text(
                    Fmt.list(
                        [
                            r.route, c.averageRate > 0 ? Fmt.rate(c.averageRate) : nil,
                            Fmt.timestamp(c.started.addingTimeInterval(c.elapsed)),
                        ]
                        .compactMap { $0 })
                )
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if warns {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help("Has notes about the speed")
                    .accessibilityLabel("Has notes about the speed")
            }
        }
        .contentShape(.rect)
        .onTapGesture {
            model.finder.opened = r.id; model.showTransfer(.finder); showMainWindow()
        }
        .contextMenu {
            Button("Show the Analysis") {
                model.finder.opened = r.id; model.showTransfer(.finder); showMainWindow()
            }
            if finished {
                Button("Verify the Copy…") {
                    model.verifyFinderCopy(c); showMainWindow()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Health

/// Small: the number of problems and the first one. Wide: up to three problems with their numbers.
private struct AttentionModule: View {
    @Environment(AppModel.self) private var model
    let module: PanelModule
    private static let rows = 3, rowHeight: CGFloat = 32, spacing: CGFloat = 8
    var body: some View {
        let issues = model.issues
        let more = issues.count > Self.rows && module.size == .wide ? String(localized: "\(issues.count - Self.rows) more") : nil
        ModuleCard(height: module.size == .small ? PanelMetrics.small : nil) {
            VStack(alignment: .leading, spacing: Self.spacing) {
                ModuleHeader(title: module.kind.title, symbol: module.kind.symbol, detail: more)
                if module.size == .small { small(issues) } else { wide(issues) }
            }
        }
        .onTapGesture {
            model.page = .section(.overview); showMainWindow()
        }
        .help("Show the overview")
    }

    private func small(_ issues: [Finding]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let first = issues.first {
                Label("\(issues.count) problems", systemImage: "exclamationmark.triangle.fill").font(.callout.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(first.title).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            } else {
                Label("No problems", systemImage: "checkmark.circle.fill").font(.callout.weight(.semibold)).foregroundStyle(.green)
                Text("\(model.volumes.count) disks checked").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxHeight: .infinity, alignment: .leading)
    }

    private func wide(_ issues: [Finding]) -> some View {
        ZStack(alignment: .top) {
            Color.clear
            if issues.isEmpty {
                ModuleNote(text: String(localized: "No problems with disks."), symbol: "checkmark.circle")
            } else {
                rows(issues)
            }
        }
        .frame(height: CGFloat(Self.rows) * Self.rowHeight + CGFloat(Self.rows - 1) * Self.spacing)
    }

    private func rows(_ issues: [Finding]) -> some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            ForEach(Array(issues.prefix(Self.rows).enumerated()), id: \.offset) { _, f in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: f.level == .critical ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(f.level == .critical ? .red : .orange).frame(width: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.title).font(.callout.weight(.medium)).lineLimit(1)
                        Text(f.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(height: Self.rowHeight, alignment: .top).accessibilityElement(children: .combine).help(f.detail)
            }
        }
    }
}

/// The findings about a connection, which another cable, port or enclosure could change.
private let connectionKinds: Set<Finding.Kind> = [.downgradedToUSB2, .cableLimit, .fasterElsewhere, .slowerThanBefore, .hub, .oldProtocol]

/// Small: the link and its limit, or what slows it down. Wide: each step from the port to the disk.
private struct ConnectionModule: View {
    @Environment(AppModel.self) private var model
    let module: PanelModule
    var body: some View {
        let v = module.volume(in: model.volumes)
        ModuleCard(height: module.size == .small ? PanelMetrics.small : 108) {
            VStack(alignment: .leading, spacing: 6) {
                ModuleHeader(title: volumeTitle(module, v), symbol: module.kind.symbol)
                if let v, let link = v.link {
                    let port = model.port(v)
                    let finding = Diagnosis.volume(v, port: port, history: model.benchmarks.results).first {
                        $0.kind.map(connectionKinds.contains) == true && $0.level.rawValue >= Finding.Level.warning.rawValue
                    }
                    if module.size == .small { small(link, finding) } else { wide(v, link, port, finding) }
                } else {
                    ModuleNote(text: v == nil ? missingText(module) : String(localized: "The disk reports no link speed."))
                }
            }
        }
        .onTapGesture { if let v = module.volume(in: model.volumes) { model.showVolume(v.id) } }
    }

    private func small(_ link: LinkInfo, _ finding: Finding?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(link.title).font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            status(link, finding).lineLimit(2)
        }
        .frame(maxHeight: .infinity, alignment: .leading)
    }

    private func status(_ link: LinkInfo, _ finding: Finding?) -> some View {
        Group {
            if let finding {
                Label(finding.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(finding.detail)
            } else {
                Text(Fmt.list([Fmt.bits(link.bitsPerSecond), String(localized: "up to \(Fmt.rate(link.ceiling))")]))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
    }

    private func wide(_ v: VolumeInfo, _ link: LinkInfo, _ port: PortInfo?, _ finding: Finding?) -> some View {
        let cable = port?.cable?.bitsPerSecond, cableLimits = Diagnosis.linkLimit(v, port: port) == .cable
        var steps: [(String, String, Bool)] = [(v.portTitle ?? "Mac", port?.thunderboltMaxBits.map(Fmt.bits) ?? "—", false)]
        if let cable { steps.append((String(localized: "Cable"), Fmt.bits(cable), cableLimits)) }
        if v.viaHub { steps.append((String(localized: "Hub"), String(localized: "Shared"), false)) }
        steps.append((link.title, Fmt.bits(link.bitsPerSecond), !cableLimits))
        if let b = model.benchmarks.latest(v) { steps.append((String(localized: "Measured Read"), Fmt.rate(b.seqRead), false)) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 4) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                    if i > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary).padding(.top, 14) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.0).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Text(s.1).font(.callout.weight(.semibold)).monospacedDigit().lineLimit(1)
                            .foregroundStyle(s.2 ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
                    .help(s.2 ? String(localized: "Sets the limit") : String())
                }
            }
            status(link, finding).lineLimit(1)
        }
    }
}

/// Small: the medium, its speed and signal. Wide: the protocol, the server and the theoretical limit as well.
private struct NetworkModule: View {
    @Environment(AppModel.self) private var model
    let module: PanelModule
    var body: some View {
        let v = module.volume(in: model.volumes), link = v.flatMap { model.networks[$0.id] }
        ModuleCard(height: module.size == .small ? PanelMetrics.small : 96) {
            VStack(alignment: .leading, spacing: 6) {
                ModuleHeader(title: volumeTitle(module, v), symbol: link.map(symbol) ?? module.kind.symbol, detail: link?.server)
                if let link {
                    if module.size == .small { small(link) } else { wide(link) }
                } else {
                    ModuleNote(text: v == nil ? missingText(module) : String(localized: "The network path is not known yet."))
                }
            }
        }
        .onTapGesture { if let v = module.volume(in: model.volumes) { model.showVolume(v.id) } }
    }

    private func symbol(_ l: NetworkLink) -> String {
        switch l.medium {
        case .wifi: "wifi"
        case .ethernet: "cable.connector.horizontal"
        case .other: "network"
        }
    }
    private var wifi: (NetworkLink) -> NetworkLink.WiFi? { { if case .wifi(let w) = $0.medium { w } else { nil } } }

    private func small(_ l: NetworkLink) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(Fmt.list([l.title, l.bitsPerSecond.map(Fmt.bits)].compactMap { $0 })).font(.callout.weight(.semibold)).lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(Fmt.list([wifi(l)?.signal.map { "\($0) dBm" }, wifi(l)?.band, l.smbVersion].compactMap { $0 }))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxHeight: .infinity, alignment: .leading)
    }

    private func wide(_ l: NetworkLink) -> some View {
        HStack(alignment: .top) {
            Stat(label: "Link Speed", value: l.bitsPerSecond.map(Fmt.bits) ?? "—", note: l.title)
            if let w = wifi(l) {
                Stat(label: "Signal", value: w.signal.map { "\($0) dBm" } ?? "—", note: w.band)
            } else {
                Stat(label: "Interface", value: l.interface, note: l.interfaceName)
            }
            Stat(
                label: "Theoretical Limit", value: l.ceiling.map(Fmt.rate) ?? "—",
                note: Fmt.list(
                    [l.smbVersion, l.isEncrypted.map { $0 ? String(localized: "Encrypted") : String(localized: "Not encrypted") }]
                        .compactMap { $0 }))
        }
    }
}

/// Small: how many ports are in use, and the power or a problem. Wide: every port in one line.
private struct PortsModule: View {
    @Environment(AppModel.self) private var model
    let module: PanelModule
    var body: some View {
        let ports = model.ports
        ModuleCard(height: module.size == .small ? PanelMetrics.small : nil) {
            VStack(alignment: .leading, spacing: 6) {
                ModuleHeader(title: module.kind.title, symbol: module.kind.symbol)
                if ports.isEmpty {
                    ModuleNote(text: String(localized: "This Mac does not report details about its ports.")).frame(minHeight: 36)
                } else if module.size == .small {
                    small(ports)
                } else {
                    ForEach(ports) { row($0) }
                }
            }
        }
        .onTapGesture {
            model.page = .section(.ports); showMainWindow()
        }
        .help("Show the ports")
    }

    private func small(_ ports: [PortInfo]) -> some View {
        let alert = ports.lazy.flatMap(Diagnosis.port).first, power = ports.compactMap(\.activePower).first
        return VStack(alignment: .leading, spacing: 3) {
            Text("\(ports.filter(\.connected).count) of \(ports.count) in use").font(.callout.weight(.semibold)).lineLimit(1)
            if let alert {
                Label(alert.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption).lineLimit(2)
            } else if let power {
                Text(Fmt.labeled(String(localized: "Power"), power.wattsText)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxHeight: .infinity, alignment: .leading)
    }

    private func row(_ p: PortInfo) -> some View {
        HStack(spacing: 8) {
            Image(systemName: p.symbol).frame(width: 18).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(p.title).font(.callout).lineLimit(1)
            Spacer(minLength: 8)
            Text(p.summary).font(.callout).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            Group {
                if p.needsAttention {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Needs attention")
                } else {
                    Circle().fill(p.connected ? Color.green : Color.clear).frame(width: 7, height: 7).accessibilityHidden(true)
                }
            }
            .frame(width: 16)
        }
        .frame(height: 20).opacity(p.connected ? 1 : 0.6).accessibilityElement(children: .combine)
    }
}

// MARK: Space and speed

/// The used space by kind of file, with the four largest kinds.
private struct ContentModule: View {
    @Environment(AppModel.self) private var model
    let module: PanelModule
    var body: some View {
        let v = module.volume(in: model.volumes)
        ModuleCard(height: 112) {
            VStack(alignment: .leading, spacing: 8) {
                ModuleHeader(
                    title: volumeTitle(module, v), symbol: module.kind.symbol,
                    detail: v.flatMap { model.breakdown.date($0) }.map { String(localized: "Counted \(Fmt.timestamp($0))") })
                if let v { content(v) } else { ModuleNote(text: missingText(module)) }
            }
        }
        .onTapGesture { if let v = module.volume(in: model.volumes) { model.analyze(v); showMainWindow() } }
        .help("Analyze the space")
    }

    @ViewBuilder
    private func content(_ v: VolumeInfo) -> some View {
        if let s = model.breakdown.shares(v) {
            SegmentBar(shares: s, total: v.total, height: 10)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], alignment: .leading, spacing: 4) {
                ForEach(KindShare.merged(s, of: v.total).prefix(4)) { KindLabel(share: $0, showsBytes: true) }
            }
            .font(.caption)
        } else {
            Meter(fraction: v.usedFraction, color: v.capacityColor, height: 10)
            HStack {
                Text(status(v)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.breakdown.running != v.id, !model.breakdown.needsPermission(v), !model.isBusy {
                    Button("Count Now") { model.breakdown.start(v) }.font(.caption)
                }
            }
        }
    }

    private func status(_ v: VolumeInfo) -> String {
        if model.breakdown.running == v.id { return String(localized: "Analyzing content…") }
        if model.breakdown.needsPermission(v) { return String(localized: "Needs Full Disk Access to count the content.") }
        return String(localized: "Not counted yet")
    }
}

/// Small: the sequential speeds. Wide: small files as well, and when the benchmark ran.
private struct BenchmarkModule: View {
    @Environment(AppModel.self) private var model
    let module: PanelModule
    var body: some View {
        let v = module.volume(in: model.volumes), b = v.flatMap { model.benchmarks.latest($0) }
        ModuleCard(height: module.size == .small ? PanelMetrics.small : 92) {
            VStack(alignment: .leading, spacing: 6) {
                ModuleHeader(
                    title: volumeTitle(module, v), symbol: module.kind.symbol,
                    detail: module.size == .wide ? b.map { String(localized: "Tested \(Fmt.timestamp($0.date))") } : nil)
                if v == nil {
                    ModuleNote(text: missingText(module))
                } else if let b {
                    if module.size == .small {
                        VStack(spacing: 6) {
                            RateValue(label: "R", name: "Sequential Read", value: Fmt.rate(b.seqRead), color: .read)
                            RateValue(label: "W", name: "Sequential Write", value: Fmt.rate(b.seqWrite), color: .write)
                        }
                        .frame(maxHeight: .infinity)
                    } else {
                        HStack {
                            Stat(label: "Sequential Read", value: Fmt.rate(b.seqRead))
                            Stat(label: "Sequential Write", value: Fmt.rate(b.seqWrite))
                            Stat(
                                label: "Small File Writes",
                                value: b.smallFilesPerSecond > 0 ? String(localized: "\(Int(b.smallFilesPerSecond)) files/s") : "—")
                        }
                    }
                } else {
                    ModuleNote(text: String(localized: "Not tested yet"))
                }
            }
        }
        .onTapGesture { if let v = module.volume(in: model.volumes) { model.benchmark(v); showMainWindow() } }
        .help("Show the benchmark")
    }
}

// MARK: Actions

/// Small: one button for every external disk. Wide: each disk with its own button as well.
private struct EjectModule: View {
    @Environment(AppModel.self) private var model
    let module: PanelModule
    var body: some View {
        let disks = model.volumes.filter(\.canEject)
        ModuleCard(height: module.size == .small ? PanelMetrics.small : nil) {
            VStack(alignment: .leading, spacing: 8) {
                ModuleHeader(title: module.kind.title, symbol: module.kind.symbol)
                if module.size == .wide {
                    ForEach(disks) { v in
                        HStack(spacing: 8) {
                            VolumeIcon(volume: v, size: 20)
                            Text(v.name).font(.callout).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(Fmt.bytes(v.total)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            Button("Eject", systemImage: "eject") { model.eject(v) }.labelStyle(.iconOnly).help("Eject the disk")
                        }
                        .frame(height: 22)
                    }
                    if disks.isEmpty { ModuleNote(text: String(localized: "No disks to eject")).frame(height: 22) }
                }
                if module.size == .small || disks.count > 1 {
                    Button {
                        disks.forEach(model.eject)
                    } label: {
                        Label(
                            disks.isEmpty ? String(localized: "No disks to eject") : String(localized: "Eject \(disks.count) disks"),
                            systemImage: "eject"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .glassButton().disabled(disks.isEmpty)
                    .frame(maxHeight: module.size == .small ? .infinity : nil)
                }
            }
        }
    }
}

/// Starts what is done most often in the window.
private struct ShortcutsModule: View {
    @Environment(AppModel.self) private var model
    let module: PanelModule
    var body: some View {
        ModuleCard(height: module.size == .small ? PanelMetrics.small : 92) {
            VStack(alignment: .leading, spacing: 6) {
                ModuleHeader(title: module.kind.title, symbol: module.kind.symbol)
                HStack(spacing: 6) {
                    item("New Transfer", "doc.badge.plus") {
                        model.showTransfer(.own); showMainWindow()
                        DispatchQueue.main.async { model.transfer.pickSources() }
                    }
                    item("Analyze Space", "square.grid.3x3.topleft.filled") {
                        if let v = model.volumes.first(where: \.isStartup) { model.analyze(v) } else { model.page = .section(.space) }
                        showMainWindow()
                    }
                    item("Verify", "checkmark.shield") {
                        model.showTransfer(.verify); showMainWindow()
                    }
                    item("Benchmark", "gauge.with.dots.needle.67percent") {
                        model.page = .section(.benchmark); showMainWindow()
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    private func item(_ title: LocalizedStringKey, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(module.size == .small ? .body : .title3).frame(height: 22)
                if module.size == .wide { Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.8) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect)
        }
        .buttonStyle(.plain).background(.fill.quaternary, in: .rect(cornerRadius: 8, style: .continuous))
        .help(title).accessibilityLabel(title)
    }
}
