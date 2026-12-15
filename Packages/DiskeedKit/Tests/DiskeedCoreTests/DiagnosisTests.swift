import XCTest

@testable import DiskeedCore

final class DiagnosisTests: XCTestCase {
    private func port(
        liquid: Bool = false, overcurrent: Int = 0, restricted: [String] = []
    ) -> PortInfo {
        PortInfo(
            key: "Port-USB-C@1", type: "USB-C", number: 1, connected: true, active: ["USB3"], supported: ["USB2", "USB3"], flipped: nil,
            cable: nil, usb3Rate: nil, usb3Signaling: nil, thunderboltBits: nil, thunderboltMaxBits: nil, powerOptions: [],
            activePower: nil, liquidDetected: liquid, overcurrentCount: overcurrent, plugCount: 0, restricted: restricted, devices: [])
    }

    private func volume(readOnly: Bool = false, available: Int64 = 500, hub: Bool = false, link: LinkInfo? = nil) -> VolumeInfo {
        VolumeInfo(
            path: "/Volumes/X", name: "X", kind: .external, fileSystem: "exfat", total: 1000, available: available, blockSize: 131_072,
            readOnly: readOnly, bsdName: "disk9s1", wholeDisk: "disk9", model: nil, protocolName: "BOT", link: link, portKey: nil,
            usb: nil, viaHub: hub, uuid: nil)
    }

    private func context(rate: Double, phase: TransferStatus.Phase = .copying, disk: DiskRate? = nil) -> Diagnosis.Context {
        var plan = CopyPlan(), status = TransferStatus()
        plan.histogram.add(10_000_000_000)
        status.phase = phase
        status.copyElapsed = 10
        status.written = Int64(rate * 10)
        status.rate = rate
        status.currentSize = 10_000_000_000
        let p = SpeedProfile(read: 1e9, write: 1e9, createOverhead: 0, openOverhead: 0, measured: true)
        let e = SpeedModel.estimate(plan.histogram, from: p, to: p, sameDisk: false)
        return Diagnosis.Context(plan: plan, estimate: e, status: status, targetDisk: disk)
    }

    func testPorts() {
        XCTAssertEqual(Diagnosis.port(port()), [])
        let found = Diagnosis.port(port(liquid: true, overcurrent: 2, restricted: ["USB3"]))
        XCTAssertEqual(found.map(\.kind), [.liquid, .accessoryBlocked, .overcurrent])
        XCTAssertEqual(found.first?.level, .critical)
    }

    func testVolumes() {
        XCTAssertEqual(Diagnosis.volume(volume(), port: nil).map(\.kind), [.largeClusters])
        let found = Diagnosis.volume(volume(readOnly: true, available: 50, hub: true, link: .usb(10e9)), port: nil).map(\.kind)
        XCTAssertEqual(found, [.oldProtocol, .hub, .largeClusters, .readOnly, .lowSpace])
    }

    func testSpeedLevels() {
        for (rate, kind) in [(9e8, Finding.Kind.speedNormal), (5e8, .speedLow), (2e8, .speedVeryLow)] {
            for phase in [TransferStatus.Phase.copying, .finished] {
                XCTAssertEqual(Diagnosis.transfer(context(rate: rate, phase: phase)).first?.kind, kind)
            }
        }
    }

    func testOtherPrograms() {
        XCTAssertTrue(Diagnosis.transfer(context(rate: 3e8, disk: DiskRate(write: 9e8))).contains { $0.kind == .destinationBusy })
        XCTAssertFalse(Diagnosis.transfer(context(rate: 3e8, disk: DiskRate(write: 3.2e8))).contains { $0.kind == .destinationBusy })
    }

    func testErrorKeepsItsCode() {
        errno = EACCES
        let e = POSIXFailure("Reading failed")
        XCTAssertEqual(e.code, EACCES)
        XCTAssertTrue(e.localizedDescription.contains(String(cString: strerror(EACCES))))
    }
}
