import DiskeedCore
import SwiftUI

/// The page of one disk.
struct VolumeView: View {
    @Environment(AppModel.self) private var model
    let volume: VolumeInfo
    @State private var smart: NVMeHealth?

    var body: some View {
        let port = model.port(volume), findings = Diagnosis.volume(volume, port: port, history: model.benchmarks.results),
            bench = model.benchmarks.latest(volume)
        Page(maxWidth: 860) {
            HStack(spacing: 20) {
                VolumeIcon(volume: volume, size: 88)
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(volume.name).font(.largeTitle.bold()).lineLimit(1)
                        Text(subtitle).foregroundStyle(.secondary).lineLimit(1)
                    }
                    StorageBar(volume: volume, height: 10, legend: 0)
                    HStack {
                        Text("\(Fmt.bytes(volume.used)) used").foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Fmt.bytes(volume.available)) of \(Fmt.bytes(volume.total)) available")
                    }
                    .font(.callout).monospacedDigit()
                }
            }
            .padding(.horizontal, 4)

            ActiveFinderCopies(records: model.finder.active.filter { $0.involves(volume) })
            if volume.link != nil { PageSection("Connection") { LinkChain(volume: volume, port: port, bench: bench) } }
            if let network { PageSection("Connection") { NetworkChain(link: network, bench: bench) } }
            StorageDetail(volume: volume)
            // macOS counts the throughput of local disks only. Zeros would look like an idle server.
            if volume.kind != .network {
                PageSection("Live Throughput") {
                    Card(padding: 20) {
                        HStack(spacing: 28) {
                            LiveNumbers(rate: model.rate(volume) ?? DiskRate()).frame(width: 150, alignment: .leading)
                            LiveChart(points: volume.wholeDisk.flatMap { model.history[$0] } ?? []).frame(height: 130)
                        }
                    }
                }
            }
            PageSection("Speed", detail: bench.map { String(localized: "Tested \(Fmt.timestamp($0.date))") }) {
                Card {
                    if let b = bench {
                        HStack {
                            Stat(label: "Sequential Read", value: Fmt.rate(b.seqRead))
                            Stat(label: "Sequential Write", value: Fmt.rate(b.seqWrite))
                            Stat(
                                label: "Small File Writes",
                                value: b.smallFilesPerSecond > 0 ? String(localized: "\(Int(b.smallFilesPerSecond)) files/s") : "—")
                        }
                    } else {
                        HStack {
                            Text("Not tested yet. A benchmark makes estimates and speed ratings use measured values.").foregroundStyle(
                                .secondary)
                            Spacer()
                            Button("Go to Benchmark") { model.benchmark(volume) }
                        }
                    }
                }
            }
            if !findings.isEmpty { PageSection("Notes") { FindingList(findings: findings) } }
            PageSection("Details") { InfoList(rows: details) }
        }
        .task(id: volume.bsdName) {
            smart = nil
            let disk = volume
            repeat {
                let reading = await Task.detached(priority: .utility) { NVMeHealth.read(disk) }.value
                guard !Task.isCancelled else { break }
                smart = reading
                if reading == nil { break }
                try? await Task.sleep(for: .seconds(60))
            } while !Task.isCancelled
        }
        .navigationTitle(volume.name)
        .withoutToolbarTitle()
        .toolbar {
            ToolbarGap(flexible: true)
            ToolbarItemGroup {
                Button("Analyze Space", systemImage: "square.grid.3x3.topleft.filled") { model.analyze(volume) }.help("Analyze used space")
                Button("Benchmark", systemImage: "gauge.with.dots.needle.67percent") { model.benchmark(volume) }.help("Benchmark this disk")
                Button("Copy Here", systemImage: "arrow.right.doc.on.clipboard") { model.copy(to: volume) }.help("Copy files to this disk")
                    .disabled(volume.readOnly)
            }
            ToolbarGap()
            ToolbarItemGroup {
                Button("Open in Finder", systemImage: "folder") { NSWorkspace.shared.open(URL(fileURLWithPath: volume.path)) }.help(
                    "Open in Finder")
                if volume.canEject { Button("Eject", systemImage: "eject") { model.eject(volume) }.help("Eject the disk") }
            }
        }
    }

    private var network: NetworkLink? { model.networks[volume.id] }

    /// For network volumes, the protocol is also the file system.
    private var showsProtocol: Bool { !volume.protocolName.isEmpty && volume.protocolName != volume.fileSystemName }

    private var subtitle: String {
        Fmt.list(
            [volume.model, volume.fileSystemName, showsProtocol ? volume.protocolTitle : nil].compactMap { $0 }.filter { !$0.isEmpty })
    }

    private var details: [(LocalizedStringKey, String)] {
        var r: [(LocalizedStringKey, String)] = [
            ("Mount Point", volume.path), ("File System", volume.fileSystemName),
        ]
        // The block size of a network volume is a transfer size.
        if volume.kind != .network { r.append(("Cluster Size", Fmt.blockSize(volume.blockSize))) }
        if showsProtocol { r.append(("Protocol", volume.protocolTitle)) }
        if let l = volume.link {
            r.append(("Link Speed", Fmt.list([l.title, Fmt.bits(l.bitsPerSecond)]))); r.append(("Theoretical Limit", Fmt.rate(l.ceiling)))
        }
        if let n = network {
            if let version = n.smbVersion { r.append(("Protocol", version)) }
            if let encrypted = n.isEncrypted { r.append(("Encryption", encrypted ? String(localized: "On") : String(localized: "Off"))) }
            r.append(("Network Interface", n.interfaceName == n.interface ? n.interface : "\(n.interfaceName) (\(n.interface))"))
        }
        if let p = volume.portTitle { r.append(("Port", p)) }
        if let d = volume.bsdName { r.append(("Device", d)) }
        r.append(("Access", volume.readOnly ? String(localized: "Read only") : String(localized: "Read and write")))
        let health = volume.ioHealth
        if let n = health.readErrors { r.append(("Driver Read Errors", n.formatted())) }
        if let n = health.writeErrors { r.append(("Driver Write Errors", n.formatted())) }
        if let n = health.readRetries { r.append(("Driver Read Retries", n.formatted())) }
        if let n = health.writeRetries { r.append(("Driver Write Retries", n.formatted())) }
        if let smart {
            if let temp = smart.celsius { r.append(("NVMe Temperature", "\(temp) °C")) }
            r.append(("NVMe Critical Warning Mask", String(format: "0x%02X", smart.warnings)))
            r.append(("Estimated Endurance Used", "\(smart.used)%"))
            if let n = smart.spare { r.append(("Available Spare", "\(n)%")) }
            if let n = smart.written { r.append(("Host Writes", Fmt.bytes(n))) }
            if let n = smart.mediaErrors { r.append(("Media Errors", n.formatted())) }
            if let n = smart.unsafeShutdowns { r.append(("Unsafe Shutdowns", n.formatted())) }
        }
        return r
    }
}

private struct ChainNode: Identifiable {
    let id: Int, symbol: String, title: String, value: String
    var limit = false
    /// Keeps the other nodes in place while the value changes.
    var minWidth: CGFloat?
}

/// The steps of a connection, joined by lines.
private struct Chain: View {
    let nodes: [ChainNode]
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(nodes) { n in
                VStack(spacing: 8) {
                    Image(systemName: n.symbol).font(.title2).foregroundStyle(n.limit ? Color.white : .primary)
                        .frame(width: 52, height: 52).background(
                            n.limit ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(.fill.tertiary), in: .circle)
                    VStack(spacing: 2) {
                        Text(n.title).font(.callout).foregroundStyle(.secondary)
                        Text(n.value).font(.headline).monospacedDigit()
                        if n.limit { Text("Sets the limit").font(.caption).foregroundStyle(Color.accentColor) }
                    }
                    .lineLimit(1)
                }
                .fixedSize().frame(minWidth: n.minWidth).accessibilityElement(children: .combine)
                if n.id < nodes.count - 1 {
                    Capsule().fill(.fill.secondary).frame(height: 3).frame(maxWidth: .infinity).padding(.horizontal, 6).padding(.top, 25)
                }
            }
        }
    }
}

/// The way from the Mac to a server. No step is marked as the limit, because the network behind the first hop is not visible.
private struct NetworkChain: View {
    let link: NetworkLink, bench: BenchmarkResult?

    var body: some View {
        Card(padding: 22) {
            VStack(alignment: .leading, spacing: 20) {
                Chain(nodes: nodes)
                if link.ceiling != nil || wifi != nil {
                    Divider()
                    HStack(alignment: .top) {
                        if let w = wifi {
                            Stat(label: "Band", value: w.band ?? "—", note: channel(w))
                            Stat(
                                label: "Signal", value: w.signal.map { "\($0) dBm" } ?? "—",
                                note: w.noise.map { String(localized: "Noise \("\($0) dBm")") })
                        }
                        Stat(
                            label: "Theoretical Limit", value: link.ceiling.map(Fmt.rate) ?? "—",
                            note: wifi == nil ? nil : String(localized: "At the current link speed"))
                    }
                }
            }
        }
    }

    private var wifi: NetworkLink.WiFi? { if case .wifi(let w) = link.medium { w } else { nil } }

    private func channel(_ w: NetworkLink.WiFi) -> String? {
        let parts = [w.channel.map { String(localized: "Channel \(String($0))") }, w.width.map { "\($0) MHz" }].compactMap { $0 }
        return parts.isEmpty ? nil : Fmt.list(parts)
    }

    private var nodes: [ChainNode] {
        let symbol =
            switch link.medium {
            case .wifi: "wifi"
            case .ethernet: "cable.connector.horizontal"
            case .other: "network"
            }
        var out = [
            ChainNode(id: 0, symbol: "laptopcomputer", title: "Mac", value: link.interfaceName),
            ChainNode(
                id: 1, symbol: symbol, title: link.title, value: link.bitsPerSecond.map(Fmt.bits) ?? String(localized: "Connected"),
                minWidth: 90),
            ChainNode(id: 2, symbol: "xserve", title: link.smbVersion ?? "SMB", value: link.server),
        ]
        if let b = bench {
            out.append(
                ChainNode(
                    id: 3, symbol: "gauge.with.dots.needle.67percent", title: String(localized: "Measured Read"), value: Fmt.rate(b.seqRead)
                ))
        }
        return out
    }
}

/// Every step from the Mac to the disk, with a mark on the one that sets the current limit.
private struct LinkChain: View {
    let volume: VolumeInfo, port: PortInfo?, bench: BenchmarkResult?

    var body: some View { Card(padding: 22) { Chain(nodes: nodes) } }

    private var nodes: [ChainNode] {
        guard let link = volume.link else { return [] }
        let cable = port?.cable?.bitsPerSecond
        let cableLimits = Diagnosis.linkLimit(volume, port: port) == .cable
        var out: [ChainNode] = []
        func add(_ s: String, _ t: String, _ v: String, _ l: Bool = false) {
            out.append(ChainNode(id: out.count, symbol: s, title: t, value: v, limit: l))
        }
        add(
            "laptopcomputer", volume.portTitle ?? "Mac",
            port?.thunderboltMaxBits.map { String(localized: "Up to \(Fmt.bits($0))") } ?? String(localized: "Connected"))
        if let cable { add("cable.connector.horizontal", String(localized: "Cable"), Fmt.bits(cable), cableLimits) }
        if volume.viaHub { add("point.3.connected.trianglepath.dotted", String(localized: "Hub"), String(localized: "Shared bandwidth")) }
        add("externaldrive", link.title, Fmt.bits(link.bitsPerSecond), !cableLimits)
        if let b = bench { add("gauge.with.dots.needle.67percent", String(localized: "Measured Read"), Fmt.rate(b.seqRead)) }
        return out
    }
}
