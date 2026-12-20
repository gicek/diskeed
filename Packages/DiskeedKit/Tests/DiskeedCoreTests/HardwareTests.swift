import XCTest
@testable import DiskeedCore

final class HardwareTests: XCTestCase {
    func testCableDecoding() {
        let a = CableInfo(vdo: 0x000A2643, vendorID: 0, isActive: false)
        XCTAssertEqual(a.speed, .usb4Gen3); XCTAssertEqual(a.watts, 240)
        let b = CableInfo(vdo: 0x00084041, vendorID: 0, isActive: false)
        XCTAssertEqual(b.speed, .gen1); XCTAssertEqual(b.watts, 100)
    }

    private func usb(speed: Double?, version: Int?, storage: Bool = true, vendor: Int? = 0x05AC, product: Int? = 0x12) -> USBDevice {
        USBDevice(
            id: 1, name: "Disk", vendor: "", vendorID: vendor, productID: product, linkBitsPerSecond: speed, usbVersion: version,
            locationID: 0, portKey: nil, isHub: false, isStorage: storage, depth: 0)
    }

    /// A value that the system does not report is left out. It must not turn into a finding.
    func testMissingUSBValuesAreLeftOut() {
        XCTAssertTrue(usb(speed: 480e6, version: 0x0210).mayBeDowngraded)
        XCTAssertFalse(usb(speed: 5e9, version: 0x0320).mayBeDowngraded)
        XCTAssertFalse(usb(speed: 480e6, version: 0x0200).mayBeDowngraded, "A USB 2.0 device")
        XCTAssertFalse(usb(speed: 480e6, version: 0x0210, storage: false).mayBeDowngraded)
        XCTAssertFalse(usb(speed: nil, version: 0x0320).mayBeDowngraded, "Unknown speed")
        XCTAssertFalse(usb(speed: 480e6, version: nil).mayBeDowngraded, "Unknown version")
        XCTAssertEqual(usb(speed: nil, version: 0x0320).versionText, "USB 3.2"); XCTAssertNil(usb(speed: nil, version: nil).versionText)
        XCTAssertEqual(usb(speed: nil, version: nil).idText, "05AC:0012"); XCTAssertNil(usb(speed: nil, version: nil, vendor: nil).idText)
    }

    func testPortLink() {
        func port(_ active: [String], restricted: [String] = [], devices: [USBDevice] = [], thunderbolt: Double? = nil) -> PortInfo {
            PortInfo(
                key: "Port-USB-C@1", type: "USB-C", number: 1, connected: true, active: active, supported: [], flipped: nil, cable: nil,
                usb3Rate: "10 Gbps", usb3Signaling: nil, thunderboltBits: thunderbolt, thunderboltMaxBits: nil, powerOptions: [],
                activePower: nil, liquidDetected: false, overcurrentCount: 0, plugCount: 0, restricted: restricted, devices: devices)
        }
        XCTAssertEqual(port(["CC", "USB2", "USB3"]).linkText, "USB 3, 10 Gbps")
        XCTAssertEqual(port(["CC", "USB2", "USB3"], restricted: ["USB3"]).link?.name, "USB 2.0", "A blocked transport is not in use")
        XCTAssertEqual(port(["CIO", "USB3"], thunderbolt: 40e9).link?.speed, "40 Gbps")
        XCTAssertNil(port(["CIO"]).link?.speed, "Unknown speed")
        XCTAssertEqual(port(["CC"], devices: [usb(speed: nil, version: nil)]).link?.name, "USB 2.0")
        XCTAssertNil(port(["CC"]).link); XCTAssertEqual(port(["DisplayPort"]).linkText, "DisplayPort")
        XCTAssertEqual(PowerOption(milliVolts: 5000, milliAmps: 1500, milliWatts: 7500).wattsText, "7.5 W")
        XCTAssertEqual(PowerOption(milliVolts: 20000, milliAmps: 5000, milliWatts: 100_000).wattsText, "100 W")
    }

    func testHelpersAddUpToTheirApp() {
        func p(_ pid: Int32, _ path: String, _ read: Double) -> ProcessRate {
            ProcessRate(pid: pid, name: (path as NSString).lastPathComponent, path: path, read: read, write: 0)
        }
        let app = "/Applications/A.app/Contents"
        let list = [
            p(30, app + "/Frameworks/H.app/Contents/MacOS/Helper", 30_000), p(20, app + "/MacOS/A", 30_000),
            p(40, "/usr/bin/quiet", 40_000),
            p(50, "/usr/bin/busy", 9e6),
        ]
        let groups = ProcessRate.grouped(list, limit: 8)
        XCTAssertEqual(groups.map(\.name), ["busy", "A"], "Helpers that are slow alone count together, and the main process names them")
        XCTAssertEqual(groups.last?.read, 60_000); XCTAssertEqual(groups.last?.pid, 20)
        XCTAssertEqual(ProcessRate.grouped(list.reversed(), limit: 8), groups, "The order of the processes does not matter")
        XCTAssertEqual(ProcessRate.grouped(list, limit: 1).map(\.name), ["busy"])
    }

    func testLinks() {
        XCTAssertEqual(LinkInfo.usb(10e9)?.name, "USB 3.2 Gen 2")
        XCTAssertNil(LinkInfo.usb(0))
        XCTAssertEqual(LinkInfo.usb(12e6)?.name, "USB 1.1"); XCTAssertEqual(LinkInfo.usb(480e6)?.name, "USB 2.0")
        XCTAssertEqual(LinkInfo.usb(5e9)?.name, "USB 3.2 Gen 1"); XCTAssertEqual(LinkInfo.usb(20e9)?.name, "USB 3.2 Gen 2x2")
        XCTAssertEqual(LinkInfo.pcie(status: 0x43, tunnelled: true)!.ceiling, 3.938e9, accuracy: 1e7)
        XCTAssertNil(LinkInfo.pcie(status: 0xFFFF, tunnelled: false))
        XCTAssertEqual(PortInspector.thunderboltBits(speed: 2, width: 2), 80e9)
        XCTAssertEqual(PortInspector.thunderboltBits(speed: 4, width: 2), 40e9)
    }

    func testSteadyProcessesKeepOrderAndLinger() {
        func p(_ n: String, _ r: Double) -> ProcessRate {
            ProcessRate(pid: 1, name: n, path: "/Applications/\(n).app/Contents/MacOS/x", read: r, write: 0)
        }
        var s = SteadyProcesses(limit: 2, hold: 6, resort: 5)
        XCTAssertEqual(s.update([p("A", 9e6), p("B", 5e6)], at: 0).map(\.name), ["A", "B"])
        XCTAssertEqual(s.update([p("A", 1e6), p("B", 50e6)], at: 1).map(\.name), ["A", "B"], "Keeps the order for a few seconds")
        XCTAssertEqual(s.update([p("B", 50e6)], at: 4).map(\.name), ["A", "B"], "Keeps a process that just stopped")
        XCTAssertEqual(s.update([p("B", 50e6)], at: 6).map(\.name), ["B", "A"], "Sorts again after the interval")
        XCTAssertEqual(
            s.update([p("B", 50e6), p("C", 60e3)], at: 6.5).map(\.name), ["B", "A"], "A less active process does not push others out")
        XCTAssertEqual(s.update([p("B", 50e6)], at: 9).map(\.name), ["B"])
    }

    /// Saved benchmarks contain these names, so the language must not change them.
    func testLinkNamesAreStable() {
        let link = LinkInfo.pcie(status: 0x44, tunnelled: true)
        XCTAssertEqual(link?.name, "Thunderbolt / USB4 PCIe 4.0 ×4")
        XCTAssertEqual(LinkInfo.displayName("USB 3.2 Gen 2"), "USB 3.2 Gen 2")
        XCTAssertTrue(LinkInfo.displayName("Thunderbolt / USB4 PCIe 4.0 ×4").hasSuffix(" PCIe 4.0 ×4"))
    }

    /// Otherwise a copy to a hidden volume looks like a copy within the startup disk.
    func testUnlistedVolumeIsNotTheStartupDisk() {
        let startup = VolumeInspector.all().filter(\.isStartup)
        XCTAssertEqual(VolumeInspector.volume(for: "/Users/Shared", in: startup)?.path, "/")
        XCTAssertNil(VolumeInspector.volume(for: "/Volumes/Not Listed/a", in: startup))
        XCTAssertNil(VolumeInspector.hiddenVolume(for: "/Volumes/Not Mounted/a"))
        XCTAssertNil(VolumeInspector.hiddenVolume(for: "/Users/Shared"))
    }

    func testPortTitles() {
        XCTAssertEqual(PortInfo.title(key: "Port-MagSafe 3@1"), "MagSafe 3")
        XCTAssertEqual(PortInfo.title(key: "Port-USB-C@3")?.contains("3"), true)
        XCTAssertNil(PortInfo.title(key: "Port"))
    }

    func testHelpersBelongToTheirApp() {
        let helper = "/Applications/A.app/Contents/Frameworks/B.app/Contents/MacOS/B"
        XCTAssertEqual(Processes.app(containing: helper), "/Applications/A.app")
        XCTAssertNil(Processes.app(containing: "/usr/bin/ditto"))
        let own = Processes.own()
        XCTAssertTrue(own.contains(getpid())); XCTAssertFalse(own.contains(1), "launchd belongs to the system")
        XCTAssertEqual(Set(own).count, own.count)
    }
}
