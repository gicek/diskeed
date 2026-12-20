import Foundation

public struct LinkInfo: Hashable, Sendable {
    /// Identifies saved benchmarks, so it is never translated. `title` is the text to show.
    public let name: String
    public let bitsPerSecond: Double
    /// The theoretical limit after line coding, in bytes per second.
    public let ceiling: Double
    /// The speed that is typically reached after protocol overhead.
    public let practical: Double

    private static let tunnelPrefix = "Thunderbolt / USB4 "

    public var title: String { Self.displayName(name) }

    /// Translates the saved name of a link or protocol.
    public static func displayName(_ name: String) -> String {
        if name == VolumeInfo.diskImageProtocol { return localized("Disk Image") }
        guard name.hasPrefix(tunnelPrefix) else { return name }
        return PortInfo.transportName("CIO") + " " + name.dropFirst(tunnelPrefix.count)
    }

    /// The link that limits a copy between two volumes.
    public static func slowest(_ a: VolumeInfo?, _ b: VolumeInfo?) -> LinkInfo? {
        [a?.link, b?.link].compactMap { $0 }.min { $0.ceiling < $1.ceiling }
    }

    public static func usb(_ bits: Double) -> LinkInfo? {
        switch bits {
        case 1..<100e6: LinkInfo(name: "USB 1.1", bitsPerSecond: 12e6, ceiling: 1.5e6, practical: 1e6)
        case 100e6..<1e9: LinkInfo(name: "USB 2.0", bitsPerSecond: 480e6, ceiling: 60e6, practical: 42e6)
        case 1e9..<6e9: LinkInfo(name: "USB 3.2 Gen 1", bitsPerSecond: 5e9, ceiling: 500e6, practical: 440e6)
        case 6e9..<15e9: LinkInfo(name: "USB 3.2 Gen 2", bitsPerSecond: 10e9, ceiling: 1212e6, practical: 1050e6)
        case 15e9...: LinkInfo(name: "USB 3.2 Gen 2x2", bitsPerSecond: 20e9, ceiling: 2424e6, practical: 2050e6)
        default: nil
        }
    }

    /// IOPCIExpressLinkStatus: bits 3:0 hold the generation, bits 9:4 the number of lanes.
    public static func pcie(status: Int, tunnelled: Bool) -> LinkInfo? {
        let gen = status & 0xF, width = (status >> 4) & 0x3F
        guard (1...6).contains(gen), (1...16).contains(width), status != 0xFFFF else { return nil }
        let gt = [2.5, 5, 8, 16, 32, 64][gen - 1]
        let bytes = gt * 1e9 / 8 * (gen <= 2 ? 0.8 : 128.0 / 130.0) * Double(width)
        return LinkInfo(
            name: "\(tunnelled ? tunnelPrefix : "")PCIe \(gen).0 ×\(width)",
            bitsPerSecond: gt * 1e9 * Double(width), ceiling: bytes, practical: bytes * 0.85)
    }
}

public struct VolumeInfo: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case internalDisk, external, network, diskImage }
    public var id: String { path }
    /// The mount point that the user sees.
    public let path: String
    public let name: String
    public let kind: Kind
    public let fileSystem: String
    public let total: Int64
    public let available: Int64
    public let blockSize: Int
    public let readOnly: Bool
    public let bsdName: String?
    /// BSD name of the whole physical disk. Links the volume to its throughput and to other volumes on the same disk.
    public let wholeDisk: String?
    public let model: String?
    /// The transport protocol, such as UASP or NVMe. Identifies saved benchmarks, so it is never translated.
    public let protocolName: String
    public let link: LinkInfo?
    public let portKey: String?
    public let usb: USBDevice?
    public let viaHub: Bool
    public let uuid: String?
    public internal(set) var rotational: Bool?
    public internal(set) var ioHealth = IOHealth()

    public var used: Int64 { max(0, total - available) }
    public var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
    /// Less than 10% of the space is available.
    public var isNearlyFull: Bool { usedFraction > 0.9 }
    public func sharesDisk(with other: VolumeInfo) -> Bool { wholeDisk != nil && wholeDisk == other.wholeDisk }
    public var isStartup: Bool { path == "/" }
    /// Where a scan begins.
    public var scanRoot: String { DataVolume.scanRoot(path) }
    public var portTitle: String? { portKey.flatMap(PortInfo.title(key:)) }
    static let diskImageProtocol = "Disk Image"
    public var protocolTitle: String { LinkInfo.displayName(protocolName) }
    /// A disk that can be the destination of a copy from Finder or the info panel.
    public var isCopyTarget: Bool { (kind == .external || kind == .network) && !isStartup && !readOnly }
    /// The startup disk and built-in disks stay.
    public var canEject: Bool { (kind == .external || kind == .network || kind == .diskImage) && !isStartup }
    public var fileSystemName: String {
        Self.networkProtocols[fileSystem]
            ?? [
                FileSystem.apfs: "APFS", FileSystem.exFAT: "exFAT", FileSystem.fat: "FAT32", FileSystem.hfs: "HFS+",
                FileSystem.ntfs: "NTFS",
            ][fileSystem]
            ?? fileSystem.uppercased()
    }
    static let networkProtocols = [FileSystem.smb: "SMB", "nfs": "NFS", "afpfs": "AFP", "webdav": "WebDAV"]
    /// Identifies saved benchmarks. Another port or link speed counts as a different condition.
    public var profileKey: String { (uuid ?? path) + "|" + (link?.name ?? protocolName) }
}

public enum VolumeInspector {
    private static let keys: Set<URLResourceKey> = [
        .volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeIsInternalKey,
        .volumeIsLocalKey, .volumeUUIDStringKey,
    ]

    /// - Parameter usbDevices: The devices, if the caller has just read them for the ports as well.
    public static func all(usbDevices: [USBDevice]? = nil) -> [VolumeInfo] {
        // `info` reads the values, so fetching them here as well would ask every server twice.
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        let devices = usbDevices ?? PortInspector.usbDevices(), mounts = mounts()
        return urls.compactMap { info($0, devices, mounts) }
            .sorted { ($0.isStartup ? 0 : 1, $0.name) < ($1.isStartup ? 0 : 1, $1.name) }
    }

    /// The volume in the list that contains a path. A volume that Finder hides is not in the list, and the result is then nil.
    public static func volume(for path: String, in list: [VolumeInfo]? = nil) -> VolumeInfo? {
        let vols = list ?? all()
        let real = (path as NSString).resolvingSymlinksInPath
        // Foundation shortens /private/tmp to /tmp, but mount points keep the long form.
        func contains(_ mount: String) -> Bool {
            [mount, mount.hasPrefix("/private/") ? String(mount.dropFirst(8)) : mount].contains { real == $0 || real.hasPrefix($0 + "/") }
        }
        let match = vols.filter { $0.path != "/" && contains($0.path) }.max { $0.path.count < $1.path.count }
        return match ?? (real.hasPrefix("/Volumes/") ? nil : vols.first { $0.isStartup })
    }

    /// The volume that contains a path in `/Volumes`, even if Finder hides it. Asks the file system, so not for the main thread.
    static func hiddenVolume(for path: String) -> VolumeInfo? {
        let parts = (path as NSString).resolvingSymlinksInPath.split(separator: "/")
        guard parts.count > 1, parts[0] == "Volumes" else { return nil }
        let root = "/Volumes/" + parts[1]
        let mounts = mounts()
        return mounts[root] == nil ? nil : info(URL(fileURLWithPath: root), PortInspector.usbDevices(), mounts)
    }

    /// What macOS knows about the mounted volumes, by mount point. Does not ask the servers of network volumes, which can take seconds.
    private static func mounts() -> [String: statfs] {
        let empty = statfs()
        var list = Array(repeating: empty, count: Int(getfsstat(nil, 0, MNT_NOWAIT)) + 8)
        let n = getfsstat(&list, Int32(list.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        return Dictionary(list.prefix(Int(max(0, n))).map { (text($0.f_mntonname), $0) }, uniquingKeysWith: { _, last in last })
    }

    private static func text<T>(_ field: T) -> String {
        withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static func info(_ url: URL, _ devices: [USBDevice], _ mounts: [String: statfs]) -> VolumeInfo? {
        var fresh = url; fresh.removeAllCachedResourceValues()
        guard let v = try? fresh.resourceValues(forKeys: keys) else { return nil }
        let path = url.path
        // The system volume of the startup disk is read only. Capacity and access come from the data volume.
        guard let fs = mounts[DataVolume.scanRoot(path)] ?? mounts[path] else { return nil }
        let from = text(fs.f_mntfromname), type = text(fs.f_fstypename)
        let bsd = from.hasPrefix("/dev/") ? String(from.dropFirst(5)) : nil

        var whole: String?, model: String?, proto = "", link: LinkInfo?, port: String?, usb: USBDevice?
        var hub = false
        var rotational: Bool?
        var health = IOHealth()
        var kind: VolumeInfo.Kind = v.volumeIsLocal == false ? .network : (v.volumeIsInternal == true ? .internalDisk : .external)

        if let bsd, let media = RegEntry.media(bsdName: bsd) {
            let chain = media.ancestry
            if let i = chain.firstIndex(where: { $0.className == "IOBlockStorageDriver" }) {
                health = IOHealth(chain[i].dict("Statistics"))
                whole = chain[..<i].last { $0.isKind(of: "IOMedia") }?.string("BSD Name")
            }
            let names = Set(chain.map(\.className))
            let usbIDs = chain.filter { $0.isKind(of: "IOUSBHostDevice") }.compactMap(\.id)
            let medium = chain.lazy.compactMap { $0.dict("Device Characteristics")?["Medium Type"] as? String }.first
            if medium == "Rotational" { rotational = true }
            if medium == "Solid State" { rotational = false }
            model = chain.lazy.compactMap { $0.dict("Device Characteristics")?["Product Name"] as? String }.first?
                .trimmingCharacters(in: .whitespaces)
            let interconnect = chain.lazy.compactMap { $0.dict("Protocol Characteristics")?["Physical Interconnect"] as? String }.first
            port = chain.lazy.compactMap { $0.string("UsbIOPort") }.first.map { ($0 as NSString).lastPathComponent }

            if chain.contains(where: { $0.className.hasPrefix("IODiskImage") || $0.className.hasPrefix("AppleDiskImage") }) {
                kind = .diskImage; proto = VolumeInfo.diskImageProtocol
            } else if let first = usbIDs.first {
                usb = devices.first { $0.id == first }
                let speeds = devices.filter { usbIDs.contains($0.id) }.compactMap(\.linkBitsPerSecond)
                // A hub on the way can be slower than the device, so use the slowest link.
                link = speeds.min().flatMap(LinkInfo.usb)
                hub = usbIDs.count > 1
                proto =
                    names.contains("IOUSBMassStorageUASDriver")
                    ? "UASP"
                    : names.contains("IOUSBMassStorageDriver") ? "BOT" : "USB"
            } else if interconnect == "Apple Fabric" {
                proto = "Apple Fabric NVMe"
            } else if interconnect == "Secure Digital" || names.contains("AppleSDXCBlockStorageDevice") {
                proto = "SD"
            } else if let pci = chain.first(where: { $0.isKind(of: "IOPCIDevice") }) {
                let tunnelled = chain.contains { $0.bool("IOPCITunnelled") }
                link = pci.int("IOPCIExpressLinkStatus").flatMap { LinkInfo.pcie(status: $0, tunnelled: tunnelled) }
                proto = names.contains { $0.contains("NVMe") } ? "NVMe" : (interconnect ?? "PCIe")
            } else {
                proto = interconnect ?? ""
            }
        } else if kind == .network {
            proto = VolumeInfo.networkProtocols[type] ?? type
        }

        return VolumeInfo(
            path: path, name: v.volumeName ?? url.lastPathComponent, kind: kind, fileSystem: type,
            total: Int64(v.volumeTotalCapacity ?? 0), available: Int64(v.volumeAvailableCapacity ?? 0),
            blockSize: Int(fs.f_bsize), readOnly: fs.f_flags & UInt32(MNT_RDONLY) != 0,
            bsdName: bsd, wholeDisk: whole, model: model, protocolName: proto, link: link, portKey: port,
            usb: usb, viaHub: hub, uuid: v.volumeUUIDString ?? (kind == .network ? share(from) : nil), rotational: rotational,
            ioHealth: health)
    }

    /// The server and share of a network volume without the user name. Another server may be mounted at the same path later.
    static func share(_ source: String) -> String? {
        guard source.hasPrefix("//") else { return source.isEmpty ? nil : source }
        let address = source.dropFirst(2), host = address.prefix { $0 != "/" }
        guard !host.isEmpty else { return nil }
        let server = host.lastIndex(of: "@").map { host[host.index(after: $0)...] } ?? host
        return "//" + server.lowercased() + address.dropFirst(host.count)
    }
}

/// The names by which macOS knows file systems, as in `VolumeInfo.fileSystem`.
public enum FileSystem {
    public static let apfs = "apfs", hfs = "hfs", exFAT = "exfat", fat = "msdos", ntfs = "ntfs", smb = "smbfs"
}

extension VolumeInfo {
    public var isAPFS: Bool { fileSystem == FileSystem.apfs }
    public var isSMB: Bool { fileSystem == FileSystem.smb }
    /// exFAT and FAT32 have neither owners nor permissions, and their clusters are large.
    public var isFAT: Bool { fileSystem == FileSystem.exFAT || fileSystem == FileSystem.fat }
    /// The formats of the Mac store extended attributes themselves. Others get them in ._ files.
    var storesMetadata: Bool { fileSystem == FileSystem.apfs || fileSystem == FileSystem.hfs }
}
