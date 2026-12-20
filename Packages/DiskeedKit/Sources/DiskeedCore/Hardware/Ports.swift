import Foundation

public struct USBDevice: Identifiable, Hashable, Sendable {
    public let id: UInt64
    public let name: String
    public let vendor: String
    public let vendorID: Int?
    public let productID: Int?
    /// Nil if the system does not report the speed of the link.
    public let linkBitsPerSecond: Double?
    /// bcdUSB, for example 0x0320.
    public let usbVersion: Int?
    public let locationID: UInt32
    public let portKey: String?
    public let isHub: Bool
    public let isStorage: Bool
    /// The number of hubs between the Mac and the device.
    public let depth: Int

    public var versionText: String? { usbVersion.map { "USB \($0 >> 8).\(($0 >> 4) & 0xF)" } }
    /// Vendor and product, such as "05AC:1234".
    public var idText: String? {
        guard let vendorID, let productID else { return nil }
        return String(format: "%04X:%04X", vendorID, productID)
    }
    /// A SuperSpeed device that runs at high speed reports bcdUSB 0x0210, as the specification requires.
    /// Without the speed or the version, nothing can be said.
    public var mayBeDowngraded: Bool {
        guard isStorage, let linkBitsPerSecond, let usbVersion else { return false }
        return linkBitsPerSecond <= 480e6 && usbVersion >= 0x0210
    }
}

public struct CableInfo: Hashable, Sendable {
    public enum Speed: Int, Sendable { case usb2 = 0, gen1, gen2, usb4Gen3, usb4Gen4 }
    public let speed: Speed?
    public let amps: Double?
    public let maxVolts: Int
    public let isActive: Bool
    public let vendorID: Int?

    /// Decodes a USB Power Delivery cable VDO. The voltage bits only apply to passive cables.
    public init(vdo: UInt32, vendorID: Int?, isActive: Bool) {
        speed = Speed(rawValue: Int(vdo & 0b111))
        switch (vdo >> 5) & 0b11 {
        case 1: amps = 3;
        case 2: amps = 5;
        default: amps = nil
        }
        maxVolts = [20, 30, 40, 50][Int((vdo >> 9) & 0b11)]
        self.isActive = isActive
        self.vendorID = vendorID
    }

    /// The data rate that the cable is rated for. A Gen 2 cable carries 10 Gbps on each of its two lanes.
    public var bitsPerSecond: Double? {
        switch speed {
        case .usb2: 480e6
        case .gen1: 5e9
        case .gen2: 20e9
        case .usb4Gen3: 40e9
        case .usb4Gen4: 80e9
        case nil: nil
        }
    }
    public var speedText: String {
        switch speed {
        case .usb2: localized("USB 2.0 only (480 Mbps)")
        case .gen1: "USB 3.2 Gen 1 (5 Gbps)"
        case .gen2: localized("USB 3.2 Gen 2 (10 Gbps per lane)")
        case .usb4Gen3: "USB4 Gen 3 (40 Gbps)"
        case .usb4Gen4: "USB4 Gen 4 (80 Gbps)"
        case nil: localized("Unknown")
        }
    }
    /// Rated power. EPR cables are rated for 50 V, but charging ends at 48 V × 5 A = 240 W.
    public var watts: Int? { amps.map { Int(Double(min(maxVolts, 48)) * $0) } }
}

public struct PowerOption: Hashable, Sendable {
    public let milliVolts: Int, milliAmps: Int, milliWatts: Int
    public var text: String {
        Fmt.significant(Double(milliVolts) / 1000, 6) + "V\u{00A0}⎓\u{00A0}" + Fmt.significant(Double(milliAmps) / 1000, 3) + "A"
    }
    /// The power with at most one decimal, such as "7.5 W".
    public var wattsText: String { Fmt.significant((Double(milliWatts) / 100).rounded() / 10, 6) + " W" }
}

public struct PortInfo: Identifiable, Hashable, Sendable {
    public var id: String { key }
    /// For example "Port-USB-C@3".
    public let key: String
    public let type: String
    public let number: Int
    public let connected: Bool
    public let active: [String]
    public let supported: [String]
    public let flipped: Bool?
    public let cable: CableInfo?
    public let usb3Rate: String?
    public let usb3Signaling: String?
    public let thunderboltBits: Double?
    public let thunderboltMaxBits: Double?
    public let powerOptions: [PowerOption]
    public let activePower: PowerOption?
    public let liquidDetected: Bool
    public let overcurrentCount: Int
    public let plugCount: Int
    public let restricted: [String]
    public var devices: [USBDevice]

    public var title: String { Self.title(type: type, number: String(number)) }

    /// The title for a key such as "Port-USB-C@3".
    static func title(key: String) -> String? {
        let parts = key.split(separator: "@")
        guard parts.count == 2, parts[0].hasPrefix("Port-") else { return nil }
        return title(type: String(parts[0].dropFirst(5)), number: String(parts[1]))
    }

    private static func title(type: String, number: String) -> String {
        switch type {
        case "USB-C": localized("USB-C Port \(number)")
        case "SD Card": localized("SD Card Slot")
        case "HDMI": localized("HDMI Port")
        default: type
        }
    }

    public static func transportName(_ t: String) -> String {
        switch t {
        case "CC": "USB-PD"
        case "USB2": "USB 2.0"
        case "USB3": "USB 3"
        case "CIO": localized("Thunderbolt / USB4")
        default: t
        }
    }

    /// The transports that are active and allowed.
    public var usable: [String] { active.filter { !restricted.contains($0) } }

    /// The fastest data link in use, and its speed if it is known.
    public var link: (name: String, speed: String?)? {
        let usable = usable
        if usable.contains("CIO") { return (Self.transportName("CIO"), thunderboltBits.map(Fmt.bits)) }
        if usable.contains("USB3") { return (Self.transportName("USB3"), usb3Rate) }
        // Some devices do not mark their USB 2 transport as active, although they are enumerated.
        if usable.contains("USB2") || devices.contains(where: { !$0.isHub }) { return (Self.transportName("USB2"), Fmt.bits(480e6)) }
        if usable.contains("DisplayPort") { return ("DisplayPort", nil) }
        return nil
    }

    public var linkText: String? { link.map { Fmt.list([$0.name] + [$0.speed].compactMap { $0 }) } }
}

public enum PortInspector {
    static func dataUInt32(_ d: Data) -> UInt32? {
        d.count >= 4 ? d.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) } : nil
    }

    public static func usbDevices() -> [USBDevice] {
        RegEntry.services("IOUSBHostDevice").compactMap { e in
            guard let id = e.id else { return nil }
            let chain = e.ancestry
            let path = chain.lazy.compactMap { $0.string("UsbIOPort") }.first
            let isHub = e.int("bDeviceClass") == 9
            let storage = e.children.contains {
                $0.isKind(of: "IOUSBHostInterface") && $0.int("bInterfaceClass") == 8
            }
            return USBDevice(
                id: id,
                name: e.string("USB Product Name") ?? e.string("kUSBProductString") ?? e.name,
                vendor: e.string("USB Vendor Name") ?? e.string("kUSBVendorString") ?? "",
                vendorID: e.int("idVendor"), productID: e.int("idProduct"),
                linkBitsPerSecond: e.int("UsbLinkSpeed").flatMap { $0 > 0 ? Double($0) : nil },
                usbVersion: e.int("bcdUSB"),
                locationID: UInt32(truncatingIfNeeded: e.int("locationID") ?? 0),
                portKey: path.map { ($0 as NSString).lastPathComponent },
                isHub: isHub, isStorage: storage,
                depth: chain.dropFirst().filter { $0.isKind(of: "IOUSBHostDevice") }.count)
        }.sorted { $0.locationID < $1.locationID }
    }

    /// - Parameter usbDevices: The devices, if the caller has just read them for the volumes as well.
    public static func ports(usbDevices: [USBDevice]? = nil) -> [PortInfo] {
        // Older Macs use AppleTCController*, with the same fields.
        var entries: [UInt64: RegEntry] = [:]
        for c in [
            "IOPort", "AppleHPMInterface", "AppleHPMInterfaceType10", "AppleHPMInterfaceType11",
            "AppleHPMInterfaceType12", "AppleTCControllerType10", "AppleTCControllerType11",
        ] {
            for e in RegEntry.services(c) { if let id = e.id { entries[id] = e } }
        }
        let devices = usbDevices ?? Self.usbDevices()

        func key(_ e: RegEntry) -> String? {
            guard let t = e.string("ParentBuiltInPortTypeDescription") ?? e.string("ParentPortTypeDescription"),
                let n = e.int("ParentBuiltInPortNumber") ?? e.int("ParentPortNumber")
            else { return nil }
            return "Port-\(t)@\(n)"
        }

        var usb3: [String: RegEntry] = [:]
        for e in RegEntry.services("IOPortTransportStateUSB3") where e.bool("Active") { if let k = key(e) { usb3[k] = e } }

        var cables: [String: CableInfo] = [:]
        for e in RegEntry.services("IOPortTransportComponentCCUSBPDSOPp") {
            // Product type 3 is a passive cable, 4 an active one. Without the type, the data cannot be decoded as a cable.
            guard let k = key(e), let m = e.dict("Metadata"), let v = m["VDOs"] as? [Data], v.count >= 4,
                let vdo = dataUInt32(v[3]), let type = (m["Product Type"] as? NSNumber)?.intValue, type == 3 || type == 4
            else { continue }
            cables[k] = CableInfo(vdo: vdo, vendorID: (m["Vendor ID"] as? NSNumber)?.intValue, isActive: type == 4)
        }

        func option(_ a: Any?) -> PowerOption? {
            guard let d = a as? [String: Any], let v = (d["Voltage (mV)"] as? NSNumber)?.intValue,
                let i = (d["Max Current (mA)"] as? NSNumber)?.intValue
            else { return nil }
            return PowerOption(
                milliVolts: v, milliAmps: i,
                milliWatts: (d["Max Power (mW)"] as? NSNumber)?.intValue ?? v * i / 1000)
        }
        var options: [String: [PowerOption]] = [:], winning: [String: PowerOption] = [:]
        for e in RegEntry.services("IOPortFeaturePowerSource") {
            guard let k = key(e) else { continue }
            if e.string("PowerSourceName")?.hasPrefix("USB-PD") == true {
                // This field is a CFSet, not an array.
                let raw = e["PowerSourceOptions"]
                options[k] = ((raw as? NSSet)?.allObjects ?? raw as? [Any] ?? []).compactMap(option)
                    .sorted { $0.milliVolts < $1.milliVolts }
            }
            if let w = option(e["WinningPowerSourceOption"]) { winning[k] = w }
        }

        var tb: [Int: (current: Double, max: Double)] = [:]
        for e in RegEntry.services("IOThunderboltPort") {
            guard e.int("Adapter Type") == 1, let s = e.string("Socket ID").flatMap({ Int($0) }) else { continue }
            let cur = thunderboltBits(speed: e.int("Current Link Speed") ?? 0, width: e.int("Current Link Width") ?? 0)
            let sup = thunderboltBits(speed: e.int("Supported Link Speed") ?? 0, width: 2)
            tb[s] = (max(tb[s]?.current ?? 0, cur), max(tb[s]?.max ?? 0, sup))
        }

        return entries.values.compactMap { e -> PortInfo? in
            // A port without a type or a number cannot be told from the others, so it is left out.
            guard let type = e.string("PortTypeDescription"), let n = e.int("PortNumber") else { return nil }
            let k = "Port-\(type)@\(n)"
            let active = e.strings("TransportsActive")
            let orient = e.int("PlugOrientation") ?? 0
            let link = type == "USB-C" ? tb[n] : nil
            return PortInfo(
                key: k, type: type, number: n, connected: e.bool("ConnectionActive"),
                active: active, supported: e.strings("TransportsSupported"),
                flipped: e.bool("ConnectionActive") && (orient == 1 || orient == 2) ? orient == 2 : nil,
                cable: cables[k],
                usb3Rate: usb3[k]?.string("DataRateDescription"),
                usb3Signaling: usb3[k]?.string("SuperSpeedSignalingDescription"),
                thunderboltBits: active.contains("CIO") ? link.flatMap { $0.current > 0 ? $0.current : nil } : nil,
                thunderboltMaxBits: link.flatMap { $0.max > 0 ? $0.max : nil },
                powerOptions: options[k] ?? [], activePower: winning[k],
                liquidDetected: e.bool("LDCM_LiquidDetected"),
                // Both counts only show when they are above zero, so a missing one says nothing.
                overcurrentCount: e.int("Overcurrent Count") ?? 0,
                plugCount: e.int("Plug Event Count") ?? 0,
                restricted: e.strings("TransportsUnauthorized"),
                devices: devices.filter { $0.portKey == k })
        }.sorted { ($0.type == "USB-C" ? 0 : 1, $0.type, $0.number) < ($1.type == "USB-C" ? 0 : 1, $1.type, $1.number) }
    }

    /// The speed field is a bit mask: 8 is 10 Gbps per lane, 4 is 20 Gbps, 2 is 40 Gbps (USB4 specification, lane adapter).
    static func thunderboltBits(speed: Int, width: Int) -> Double {
        let lane: Double = speed & 2 != 0 ? 40e9 : speed & 4 != 0 ? 20e9 : speed & 8 != 0 ? 10e9 : 0
        return lane * Double(max(0, min(width, 2)))
    }
}
