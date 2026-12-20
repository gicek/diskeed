import DiskeedCore
import SwiftUI

struct PortsView: View {
    @Environment(AppModel.self) private var model
    @State private var selected: String?

    var body: some View {
        let port =
            model.ports.first { $0.key == selected } ?? model.ports.first { p in model.volumes.contains { $0.portKey == p.key } }
            ?? model.ports.first(where: \.connected) ?? model.ports.first
        Group {
            if let port {
                Page(maxWidth: 860) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 124), spacing: 12)], spacing: 12) {
                        ForEach(model.ports) { p in PortTile(port: p, selected: p.key == port.key) { selected = p.key } }
                    }
                    PortDetail(port: port)
                }
            } else {
                ContentUnavailableView(
                    "Port information is not available", systemImage: "cable.connector.slash",
                    description: Text(
                        "This Mac does not report details about its ports. The connection of each disk is shown on its own page."))
            }
        }
        .navigationTitle("Ports")
        .navigationSubtitle("\(model.ports.filter(\.connected).count) connected")
    }
}

extension PortInfo {
    var symbol: String {
        switch type {
        case "SD Card": "sdcard"
        case "HDMI": "display"
        case let t where t.hasPrefix("MagSafe"): "powerplug"
        default: "cable.connector"
        }
    }

    /// One line about the state, for a tile or a row.
    var summary: String {
        guard connected else { return String(localized: "Idle") }
        if let w = activePower { return w.wattsText }
        // The speed says more than the name, which the detail below repeats.
        return link.map { $0.speed ?? $0.name } ?? String(localized: "Connected")
    }

    /// Needs the user: a blocked accessory or liquid in the port.
    var needsAttention: Bool { !restricted.isEmpty || liquidDetected }
}

private struct PortTile: View {
    let port: PortInfo, selected: Bool, action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: port.symbol).font(.title2)
                    Spacer()
                    if port.needsAttention {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(selected ? Color.white : .orange).font(.callout)
                    } else if port.connected {
                        Circle().fill(selected ? Color.white : .green).frame(width: 8, height: 8)
                    }
                }
                .frame(height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(port.title).font(.headline).lineLimit(1).minimumScaleFactor(0.85).frame(height: 18)
                    Text(port.summary).font(.callout).lineLimit(1).foregroundStyle(
                        selected ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                }
            }
            .padding(14).foregroundStyle(selected ? Color.white : .primary)
            .background(
                selected ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(Color.cardFill),
                in: .rect(cornerRadius: 18, style: .continuous)
            )
            .opacity(port.connected || selected ? 1 : 0.65).contentShape(.rect(cornerRadius: 18))
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct PortDetail: View {
    @Environment(AppModel.self) private var model
    let port: PortInfo

    var body: some View {
        let volumes = model.volumes.filter { $0.portKey == port.key }
        let alerts = Diagnosis.port(port)
        if !alerts.isEmpty { FindingList(findings: alerts) }
        if !port.supported.isEmpty {
            PageSection("Protocols") {
                Card {
                    HStack(spacing: 0) {
                        ForEach(port.supported.filter { $0 != "CC" }, id: \.self) { t in
                            let on = port.active.contains(t) && !port.restricted.contains(t)
                            VStack(spacing: 6) {
                                Image(systemName: on ? "checkmark.circle.fill" : "circle.dotted").font(.title2).foregroundStyle(
                                    on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
                                Text(PortInfo.transportName(t)).font(.callout.weight(on ? .medium : .regular)).foregroundStyle(
                                    on ? .primary : .secondary)
                            }
                            .frame(maxWidth: .infinity).accessibilityElement(children: .ignore)
                            .accessibilityLabel(
                                Fmt.list([PortInfo.transportName(t), on ? String(localized: "in use") : String(localized: "not in use")]))
                        }
                    }
                }
            }
        }
        if !port.devices.isEmpty || !volumes.isEmpty {
            PageSection("Connected Devices") {
                Card {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(port.devices) { d in device(d) }
                        ForEach(volumes) { v in
                            Button {
                                model.page = .volume(v.id)
                            } label: {
                                HStack(spacing: 12) {
                                    VolumeIcon(volume: v, size: 32)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(v.name);
                                        Text(Fmt.list([v.protocolTitle, v.fileSystemName].filter { !$0.isEmpty })).font(.callout)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(); Image(systemName: "chevron.right").font(.callout).foregroundStyle(.tertiary)
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        if port.connected, port.type == "USB-C" || port.cable != nil {
            PageSection("Cable") {
                if let c = port.cable {
                    InfoList(rows: [
                        ("Maximum Speed", c.speedText), ("Maximum Power", c.watts.map { "\($0) W" } ?? String(localized: "Unknown")),
                        ("Type", c.isActive ? String(localized: "Active") : String(localized: "Passive")),
                    ])
                } else {
                    Card {
                        Text("This cable has no e-marker chip, or the chip provides no information, so its capability is unknown.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        if port.activePower != nil || !port.powerOptions.isEmpty { PageSection("Power") { InfoList(rows: power) } }
        PageSection("Port Information") { InfoList(rows: info) }
    }

    private func device(_ d: USBDevice) -> some View {
        HStack(spacing: 12) {
            Image(systemName: d.isHub ? "point.3.connected.trianglepath.dotted" : d.isStorage ? "externaldrive" : "circle.grid.2x1")
                .frame(width: 32, height: 32).background(.fill.tertiary, in: .circle)
            VStack(alignment: .leading, spacing: 1) {
                Text(d.name).lineLimit(1)
                Text(Fmt.list([d.vendor, d.versionText, d.idText].compactMap { $0 }.filter { !$0.isEmpty })).font(.callout)
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            // A symbol as well, because a color alone does not reach everyone.
            if d.mayBeDowngraded {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help("Runs slower than the device supports")
                    .accessibilityLabel("Runs slower than the device supports")
            }
            if let bits = d.linkBitsPerSecond {
                Text(Fmt.bits(bits)).monospacedDigit().foregroundStyle(d.mayBeDowngraded ? Color.orange : .secondary)
            }
        }
        .padding(.leading, CGFloat(d.depth) * 22).accessibilityElement(children: .combine)
    }

    private var power: [(LocalizedStringKey, String)] {
        var r: [(LocalizedStringKey, String)] = []
        if let w = port.activePower { r.append(("Current", Fmt.list([w.text, w.wattsText]))) }
        if !port.powerOptions.isEmpty { r.append(("Charger Supports", Fmt.list(port.powerOptions.map(\.text)))) }
        return r
    }
    private var info: [(LocalizedStringKey, String)] {
        var r: [(LocalizedStringKey, String)] = [
            (
                "State",
                port.connected
                    ? port.linkText ?? (port.activePower != nil ? String(localized: "Supplying power") : String(localized: "Connected"))
                    : String(localized: "Idle")
            )
        ]
        if port.active.contains("USB3"), let s = port.usb3Signaling { r.append(("USB 3 Signaling", s)) }
        if let m = port.thunderboltMaxBits { r.append(("Thunderbolt / USB4 Capability", String(localized: "Up to \(Fmt.bits(m))"))) }
        if let f = port.flipped { r.append(("Plug Orientation", f ? String(localized: "Flipped") : String(localized: "Normal"))) }
        if port.plugCount > 0 { r.append(("Plug Events", String(localized: "\(port.plugCount) since startup"))) }
        return r
    }
}
