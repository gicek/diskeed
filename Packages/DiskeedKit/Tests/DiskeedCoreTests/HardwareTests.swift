import XCTest
@testable import DiskeedCore

final class HardwareTests: XCTestCase {
    func testCableDecoding() {
        let a = CableInfo(vdo: 0x000A2643, vendorID: 0, isActive: false)
        XCTAssertEqual(a.speed, .usb4Gen3); XCTAssertEqual(a.watts, 240)
        let b = CableInfo(vdo: 0x00084041, vendorID: 0, isActive: false)
        XCTAssertEqual(b.speed, .gen1); XCTAssertEqual(b.watts, 100)
    }

    func testLinks() {
        XCTAssertEqual(LinkInfo.usb(10e9)?.name, "USB 3.2 Gen 2")
        XCTAssertNil(LinkInfo.usb(0))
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
    }
}
