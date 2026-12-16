import CoreWLAN
import Foundation
import SystemConfiguration

/// The network connection between this Mac and the server of a network volume.
///
/// Not part of `VolumeInfo`, because the speed of Wi-Fi changes all the time and must not change the identity of a benchmark.
public struct NetworkLink: Hashable, Sendable {
    public enum Medium: Hashable, Sendable { case ethernet, wifi(WiFi), other }

    public struct WiFi: Hashable, Sendable {
        /// Such as "Wi-Fi 6". Nil for a mode that this version does not know.
        public var mode: String?
        /// Such as "5 GHz".
        public var band: String?
        public var channel: Int?
        /// In MHz.
        public var width: Int?
        /// In dBm. Closer to zero is stronger.
        public var signal: Int?
        public var noise: Int?
    }

    /// Such as "en0".
    public var interface: String
    /// The name in System Settings.
    public var interfaceName: String
    public var medium: Medium
    /// The speed that the interface negotiated, which is the limit of this hop. Nil if macOS does not report it.
    public var bitsPerSecond: Double?
    /// The server without the Bonjour suffix.
    public var server: String
    /// Such as "SMB 3.1.1".
    public var smbVersion: String?
    public var isEncrypted: Bool?

    /// The negotiated speed in bytes per second, before any protocol overhead.
    public var ceiling: Double? { bitsPerSecond.map { $0 / 8 } }

    public var title: String {
        switch medium {
        case .wifi(let w): w.mode ?? "Wi-Fi"
        case .ethernet: localized("Ethernet")
        case .other: interfaceName
        }
    }

    // MARK: Decoding

    static func wifiMode(_ mode: Int, band: Int) -> String? {
        switch mode {
        case 1: "802.11a"
        case 2: "802.11b"
        case 3: "802.11g"
        case 4: "Wi-Fi 4"
        case 5: "Wi-Fi 5"
        case 6: band == 3 ? "Wi-Fi 6E" : "Wi-Fi 6"
        case 7: "Wi-Fi 7"
        default: nil
        }
    }

    /// "nas" for "//nas._smb._tcp.local/home", as in `VolumeInspector.share`.
    static func serverName(_ source: String) -> String? {
        guard source.hasPrefix("//") else { return nil }
        var host = String(source.dropFirst(2).prefix { $0 != "/" })
        if let at = host.lastIndex(of: "@") { host = String(host[host.index(after: at)...]) }
        host = host.removingPercentEncoding ?? host
        if let service = host.range(of: "._smb._tcp") { host = String(host[..<service.lowerBound]) }
        if host.lowercased().hasSuffix(".local") { host = String(host.dropLast(6)) }
        return host.isEmpty ? nil : host
    }

    /// The address of the main connection in the output of `smbutil multichannel -f json`.
    static func serverAddress(_ json: Data) -> String? {
        guard let volumes = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
            let volume = volumes.values.first as? [String: Any],
            let channels = volume["multi_channel_status"] as? [String: [String: Any]]
        else { return nil }
        let main = channels.values.first { ($0["flags"] as? [String])?.contains("main") ?? false }
        return (main ?? channels.values.first)?["server_inet"] as? String
    }

    /// The version and the encryption in the output of `smbutil statshares`.
    static func session(_ text: String) -> (version: String?, isEncrypted: Bool?) {
        var values: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(whereSeparator: \.isWhitespace)
            if parts.count >= 2 { values[String(parts[parts.count - 2])] = String(parts[parts.count - 1]) }
        }
        let version = values["SMB_VERSION"].flatMap { $0.hasPrefix("SMB_") ? "SMB " + $0.dropFirst(4) : nil }
        return (version, values["SMB_CURR_ENCRYPT_ALGORITHM"].map { $0 != "OFF" })
    }
}

/// Finds the network connection of SMB volumes. Blocks, and is used on one queue only.
public final class NetworkInspector {
    private struct Session { let address: String, version: String?, isEncrypted: Bool?, read: Double }
    private var sessions: [String: Session] = [:]
    /// When the session of a volume could not be read.
    private var failures: [String: Double] = [:]
    /// A server can get another address when macOS connects again.
    private static let lifetime = 30.0

    public init() {}

    /// The connections by `VolumeInfo.id`. Volumes whose connection is unknown are left out.
    public func links(_ volumes: [VolumeInfo]) -> [String: NetworkLink] {
        let shares = volumes.filter { $0.fileSystem == "smbfs" }
        sessions = sessions.filter { id, _ in shares.contains { $0.id == id } }
        failures = failures.filter { id, _ in shares.contains { $0.id == id } }
        guard !shares.isEmpty else { return [:] }
        let interfaces = Interfaces()
        var out: [String: NetworkLink] = [:]
        for v in shares {
            guard let session = session(v.path), let name = interfaces.route(to: session.address) else { continue }
            out[v.id] = interfaces.link(
                name, server: v.uuid.flatMap(NetworkLink.serverName) ?? session.address, version: session.version,
                isEncrypted: session.isEncrypted)
        }
        return out
    }

    private func session(_ path: String) -> Session? {
        if let known = sessions[path], now() - known.read < Self.lifetime { return known }
        sessions[path] = nil
        // A server that does not answer takes seconds each time, so a failure is not tried again at once either.
        if let last = failures[path], now() - last < Self.lifetime { return nil }
        failures[path] = nil
        guard let address = Self.smbutil("multichannel", "-m", path, "-f", "json").flatMap(NetworkLink.serverAddress) else {
            failures[path] = now()
            return nil
        }
        let details = Self.smbutil("statshares", "-m", path).map { NetworkLink.session(String(decoding: $0, as: UTF8.self)) }
        let new = Session(address: address, version: details?.version, isEncrypted: details?.isEncrypted, read: now())
        sessions[path] = new
        return new
    }

    /// Asks macOS about its SMB sessions. Nil if that fails or takes too long.
    private static func smbutil(_ arguments: String...) -> Data? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/smbutil")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let timeout = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        let pid = process.processIdentifier
        // Asks the tool to end, and ends it a second later if it does not. Never once the tool was waited for: its
        // process ID can belong to another process by then.
        let state = Locked((asked: false, ended: false))
        timeout.schedule(deadline: .now() + 3, repeating: 1)
        timeout.setEventHandler {
            state.withLock {
                guard !$0.ended else { return }
                kill(pid, $0.asked ? SIGKILL : SIGTERM)
                $0.asked = true
            }
        }
        timeout.resume()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        state.withLock { $0.ended = true }
        timeout.cancel()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }
}

/// The network interfaces at one moment.
private struct Interfaces {
    private var addresses: [(interface: String, address: String)] = []
    private var known: [String: (type: String, name: String)] = [:]

    init() {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return }
        defer { freeifaddrs(list) }
        var next = list
        while let entry = next?.pointee {
            next = entry.ifa_next
            guard let address = entry.ifa_addr, entry.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            let name = String(cString: entry.ifa_name)
            if let text = Self.text(address) { addresses.append((name, text)) }
        }
        for case let i as SCNetworkInterface in SCNetworkInterfaceCopyAll() as NSArray {
            guard let name = SCNetworkInterfaceGetBSDName(i) as String?, let type = SCNetworkInterfaceGetInterfaceType(i) as String? else {
                continue
            }
            known[name] = (type, SCNetworkInterfaceGetLocalizedDisplayName(i) as String? ?? name)
        }
    }

    /// The interface on which macOS would reach an address. Connecting a UDP socket only looks up the route and sends nothing.
    func route(to address: String) -> String? {
        var hints = addrinfo(), result: UnsafeMutablePointer<addrinfo>?
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        hints.ai_socktype = SOCK_DGRAM
        guard getaddrinfo(address, "445", &hints, &result) == 0, let target = result?.pointee else { return nil }
        defer { freeaddrinfo(result) }
        let fd = socket(target.ai_family, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard connect(fd, target.ai_addr, target.ai_addrlen) == 0 else { return nil }
        var own = sockaddr_storage(), length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let text: String? = withUnsafeMutablePointer(to: &own) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) == 0 ? Self.text($0) : nil }
        }
        return addresses.first { $0.address == text }?.interface
    }

    func link(_ name: String, server: String, version: String?, isEncrypted: Bool?) -> NetworkLink {
        let type = known[name]?.type
        var medium = NetworkLink.Medium.other, speed = Self.speed(name)
        if type == kSCNetworkInterfaceTypeIEEE80211 as String {
            var w = NetworkLink.WiFi()
            if let i = CWWiFiClient.shared().interface(withName: name) {
                let channel = i.wlanChannel(), band = channel?.channelBand.rawValue ?? 0
                w.mode = NetworkLink.wifiMode(i.activePHYMode().rawValue, band: band)
                w.band = [1: "2.4 GHz", 2: "5 GHz", 3: "6 GHz"][band]
                w.channel = channel?.channelNumber
                w.width = channel.flatMap { [1: 20, 2: 40, 3: 80, 4: 160][$0.channelWidth.rawValue] }
                w.signal = i.rssiValue() == 0 ? nil : i.rssiValue()
                w.noise = i.noiseMeasurement() == 0 ? nil : i.noiseMeasurement()
                speed = i.transmitRate() > 0 ? i.transmitRate() * 1e6 : nil
            }
            medium = .wifi(w)
        } else if type == kSCNetworkInterfaceTypeEthernet as String {
            medium = .ethernet
        }
        return NetworkLink(
            interface: name, interfaceName: known[name]?.name ?? name, medium: medium, bitsPerSecond: speed, server: server,
            smbVersion: version, isEncrypted: isEncrypted)
    }

    /// The 64-bit counters, because the older ones cannot hold more than 4 Gbps.
    private static func speed(_ name: String) -> Double? {
        var mib = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(if_nametoindex(name))], size = 0
        guard mib[5] > 0, sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 6, &buffer, &size, nil, 0) == 0, size >= MemoryLayout<if_msghdr2>.size else { return nil }
        let header = buffer.withUnsafeBytes { $0.loadUnaligned(as: if_msghdr2.self) }
        guard Int32(header.ifm_type) == RTM_IFINFO2, header.ifm_data.ifi_baudrate > 0 else { return nil }
        return Double(header.ifm_data.ifi_baudrate)
    }

    private static func text(_ address: UnsafePointer<sockaddr>) -> String? {
        guard [AF_INET, AF_INET6].contains(Int32(address.pointee.sa_family)) else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0
        else { return nil }
        return String(cBuffer: buffer)
    }
}
