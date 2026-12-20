import XCTest

@testable import DiskeedCore

final class DiagnosisTests: XCTestCase {
    private func port(
        liquid: Bool = false, overcurrent: Int = 0, restricted: [String] = [], cable: CableInfo.Speed? = nil
    ) -> PortInfo {
        PortInfo(
            key: "Port-USB-C@1", type: "USB-C", number: 1, connected: true, active: ["USB3"], supported: ["USB2", "USB3"], flipped: nil,
            cable: cable.map { CableInfo(vdo: UInt32($0.rawValue), vendorID: nil, isActive: false) }, usb3Rate: nil, usb3Signaling: nil,
            thunderboltBits: nil, thunderboltMaxBits: nil, powerOptions: [],
            activePower: nil, liquidDetected: liquid, overcurrentCount: overcurrent, plugCount: 0, restricted: restricted, devices: [])
    }

    private func volume(
        readOnly: Bool = false, available: Int64 = 500, hub: Bool = false, link: LinkInfo? = nil, usb: USBDevice? = nil,
        uuid: String? = nil
    ) -> VolumeInfo {
        VolumeInfo(
            path: "/Volumes/X", name: "X", kind: .external, fileSystem: "exfat", total: 1000, available: available, blockSize: 131_072,
            readOnly: readOnly, bsdName: "disk9s1", wholeDisk: "disk9", model: nil, protocolName: "BOT", link: link, portKey: nil,
            usb: usb, viaHub: hub, uuid: uuid)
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

    /// The page of a disk marks the same part as the finding names.
    func testLinkLimit() {
        func kinds(_ link: Double, _ cable: CableInfo.Speed?) -> [Finding.Kind?] {
            Diagnosis.volume(volume(link: .usb(link)), port: port(cable: cable)).map(\.kind).filter { $0 == .cableLimit }
        }
        XCTAssertNil(Diagnosis.linkLimit(volume(), port: port(cable: .gen1)), "Without a link, nothing is marked")
        XCTAssertEqual(Diagnosis.linkLimit(volume(link: .usb(5e9)), port: nil), .link)
        XCTAssertEqual(Diagnosis.linkLimit(volume(link: .usb(5e9)), port: port()), .link, "A cable without a chip is unknown")
        XCTAssertEqual(Diagnosis.linkLimit(volume(link: .usb(10e9)), port: port(cable: .gen2)), .link, "The cable could do more")
        XCTAssertEqual(Diagnosis.linkLimit(volume(link: .usb(5e9)), port: port(cable: .gen1)), .cable)
        XCTAssertEqual(kinds(5e9, .gen1), [.cableLimit]); XCTAssertEqual(kinds(10e9, .gen2), []); XCTAssertEqual(kinds(5e9, nil), [])
        XCTAssertEqual(Diagnosis.linkLimit(volume(link: .usb(480e6)), port: port(cable: .usb2)), .cable)
        XCTAssertEqual(kinds(480e6, .usb2), [], "The finding about USB 2.0 covers this")
    }

    func testDowngradeNeedsKnownValues() {
        XCTAssertEqual(Diagnosis.volume(volume(usb: device(480e6)), port: nil).first?.kind, .downgradedToUSB2)
        XCTAssertFalse(Diagnosis.volume(volume(usb: device(nil)), port: nil).contains { $0.kind == .downgradedToUSB2 })
    }

    private func device(_ speed: Double?) -> USBDevice {
        USBDevice(
            id: 1, name: "", vendor: "", vendorID: nil, productID: nil, linkBitsPerSecond: speed, usbVersion: 0x0320, locationID: 0,
            portKey: nil, isHub: false, isStorage: true, depth: 0)
    }

    private func bench(_ key: String, link: String, read: Double, port: String? = nil) -> BenchmarkResult {
        var r = BenchmarkResult()
        r.volumeKey = key; r.linkName = link; r.seqRead = read; r.portKey = port
        return r
    }

    /// A downgrade names what the disk reached before, or else the typical values of both versions.
    func testDowngradeStatesTheGain() throws {
        let slow = volume(link: .usb(480e6), usb: device(480e6), uuid: "U")
        let typical = try XCTUnwrap(Diagnosis.volume(slow, port: nil).first { $0.kind == .downgradedToUSB2 })
        XCTAssertTrue(typical.detail.contains(Fmt.rate(42e6))); XCTAssertTrue(typical.detail.contains(Fmt.rate(440e6)))
        XCTAssertTrue(typical.detail.contains(Fmt.factor(440.0 / 42)))

        let own = try XCTUnwrap(
            Diagnosis.volume(slow, port: nil, history: [bench("U|USB 2.0", link: "USB 2.0", read: 20e6)]).first {
                $0.kind == .downgradedToUSB2
            })
        XCTAssertTrue(own.detail.contains(Fmt.rate(20e6)), "Measured over this link"); XCTAssertTrue(own.detail.contains(Fmt.factor(22)))
        XCTAssertFalse(own.detail.contains(Fmt.rate(42e6)))

        let history = [
            bench("U|USB 3.2 Gen 1", link: "USB 3.2 Gen 1", read: 300e6),
            bench("U|USB 3.2 Gen 2", link: "USB 3.2 Gen 2", read: 900e6, port: "Port-USB-C@2"),
            bench("V|USB 3.2 Gen 2", link: "USB 3.2 Gen 2", read: 2000e6), bench("U|USB 2.0", link: "USB 2.0", read: 30e6),
        ]
        let measured = try XCTUnwrap(Diagnosis.volume(slow, port: nil, history: history).first { $0.kind == .downgradedToUSB2 })
        XCTAssertTrue(measured.detail.contains(Fmt.rate(900e6)), "The fastest result of this disk, not that of another disk")
        XCTAssertTrue(measured.detail.contains(Fmt.rate(30e6)), "The benchmark over the current link counts before the typical value")
        XCTAssertTrue(measured.detail.contains(Fmt.factor(30))); XCTAssertTrue(measured.detail.contains("2"), "The port of that time")
        XCTAssertFalse(measured.detail.contains(Fmt.rate(440e6)))
        XCTAssertFalse(Diagnosis.volume(slow, port: nil, history: history).contains { $0.kind == .fasterElsewhere }, "Said once")
    }

    func testFasterOverAnotherConnection() {
        let fast = bench("U|USB 3.2 Gen 2", link: "USB 3.2 Gen 2", read: 900e6)
        func found(_ v: VolumeInfo, _ history: [BenchmarkResult]) -> Finding? {
            Diagnosis.volume(v, port: nil, history: history).first { $0.kind == .fasterElsewhere }
        }
        let gen1 = volume(link: .usb(5e9), uuid: "U")
        XCTAssertEqual(found(gen1, [fast])?.level, .warning)
        XCTAssertTrue(found(gen1, [fast])?.detail.contains(Fmt.factor(900.0 / 440)) ?? false, "Against the typical speed of the link")
        let now = bench("U|USB 3.2 Gen 1", link: "USB 3.2 Gen 1", read: 400e6)
        XCTAssertTrue(found(gen1, [fast, now])?.detail.contains(Fmt.rate(400e6)) ?? false)
        XCTAssertNil(found(volume(link: .usb(5e9)), [fast]), "Without a UUID, the disk cannot be recognized")
        XCTAssertNil(found(volume(link: .usb(5e9), uuid: "V"), [fast]), "Another disk")
        XCTAssertNil(found(volume(link: .usb(10e9), uuid: "U"), [fast]), "The same link")
        XCTAssertNil(found(volume(uuid: "U"), [fast]), "Without a link, nothing is known")
        let slower = bench("U|USB 3.2 Gen 2", link: "USB 3.2 Gen 2", read: 450e6)
        XCTAssertNil(found(gen1, [slower]), "The current link could carry this, so it is not the limit")
        let gen2 = bench("U|USB 3.2 Gen 2x2", link: "USB 3.2 Gen 2x2", read: 1300e6)
        XCTAssertNil(found(volume(link: .usb(10e9), uuid: "U"), [gen2]), "Less than half as fast again is not worth a warning")
    }

    func testSlowerThanBefore() {
        func result(_ read: Double, _ write: Double) -> BenchmarkResult {
            var r = bench("U|USB 3.2 Gen 2", link: "USB 3.2 Gen 2", read: read)
            r.seqWrite = write
            return r
        }
        let v = volume(link: .usb(10e9), uuid: "U")
        func found(_ history: [BenchmarkResult]) -> Finding? {
            Diagnosis.volume(v, port: nil, history: history).first { $0.kind == .slowerThanBefore }
        }
        XCTAssertNil(found([result(900e6, 800e6)]), "One result has nothing to compare with")
        XCTAssertNil(found([result(900e6, 800e6), result(700e6, 600e6)]), "Benchmarks vary")
        let write = found([result(900e6, 800e6), result(950e6, 300e6), result(880e6, 400e6)])
        XCTAssertEqual(write?.level, .warning)
        XCTAssertTrue(write?.detail.contains(Fmt.rate(800e6)) ?? false, "Against the best earlier result")
        XCTAssertTrue(write?.detail.contains(Fmt.percent(0.5)) ?? false); XCTAssertFalse(write?.detail.contains(Fmt.rate(950e6)) ?? true)
        XCTAssertNotNil(found([result(900e6, 800e6), result(500e6, 800e6)]))
        XCTAssertNil(found([result(400e6, 300e6), result(900e6, 800e6)]), "Faster than before")
        var other = result(2000e6, 2000e6)
        other.volumeKey = "U|USB 3.2 Gen 2x2"
        XCTAssertNil(found([other, result(900e6, 800e6)]), "Another link is another condition")
    }

    func testWhetherTheConnectionLimits() {
        func kinds(_ link: Double, _ read: Double, usb: USBDevice? = nil) -> [Finding.Kind?] {
            let v = volume(link: .usb(link), usb: usb, uuid: "U")
            return Diagnosis.volume(v, port: nil, history: [bench(v.profileKey, link: "", read: read)]).map(\.kind)
        }
        XCTAssertTrue(kinds(5e9, 420e6).contains(.linkLimits)); XCTAssertTrue(kinds(10e9, 420e6).contains(.linkHeadroom))
        XCTAssertFalse(kinds(10e9, 800e6).contains { $0 == .linkLimits || $0 == .linkHeadroom }, "In between, nothing is certain")
        XCTAssertEqual(kinds(480e6, 40e6, usb: device(480e6)).filter { $0 == .linkLimits }, [], "The downgrade says it already")
        XCTAssertFalse(
            Diagnosis.volume(volume(link: .usb(5e9), uuid: "U"), port: nil).contains { $0.kind == .linkLimits }, "Not without a benchmark")
    }

    func testFormatCost() {
        func plan(files: Int, size: Int64, fileSystem: String = "exfat", kind: VolumeInfo.Kind = .external) -> CopyPlan {
            var p = CopyPlan()
            let cluster: Int64 = 131_072
            for _ in 0..<files { p.histogram.add(size) }
            p.allocatedBytes = Int64(files) * ((size + cluster - 1) / cluster * cluster)
            p.targetVolume = VolumeInfo(
                path: "/Volumes/X", name: "X", kind: kind, fileSystem: fileSystem, total: 1 << 40, available: 1 << 39,
                blockSize: Int(cluster), readOnly: false, bsdName: nil, wholeDisk: nil, model: nil, protocolName: "UAS", link: nil,
                portKey: nil, usb: nil, viaHub: false, uuid: nil)
            return p
        }
        let typical = SpeedProfile(read: 4e8, write: 4e8, createOverhead: 2e-3, openOverhead: 1e-3, measured: false)
        let small = Diagnosis.format(plan(files: 50_000, size: 10_000), target: typical)
        XCTAssertEqual(small?.kind, .formatCost)
        // 50,000 files waste 121,072 bytes each on exFAT and 2,048 on APFS, and take 1.7 ms longer to create.
        XCTAssertTrue(small?.detail.contains(Fmt.bytes(50_000 * (121_072 - 2048))) ?? false)
        XCTAssertTrue(small?.detail.contains(Fmt.duration(85)) ?? false); XCTAssertTrue(small?.title.contains("exFAT") ?? false)
        XCTAssertNil(Diagnosis.format(plan(files: 20, size: 5_000_000_000), target: typical), "Large files lose nothing")
        XCTAssertNil(Diagnosis.format(plan(files: 50_000, size: 10_000, fileSystem: "apfs"), target: typical))
        XCTAssertNil(Diagnosis.format(plan(files: 50_000, size: 10_000, kind: .network), target: typical))
        let fast = SpeedProfile(read: 4e8, write: 4e8, createOverhead: 0.3e-3, openOverhead: 1e-4, measured: true)
        let spaceOnly = Diagnosis.format(plan(files: 50_000, size: 10_000), target: fast)
        XCTAssertNotNil(spaceOnly); XCTAssertFalse(spaceOnly?.detail.contains(Fmt.duration(85)) ?? true)
    }

    func testArchiveGain() {
        let p = SpeedProfile(read: 100e6, write: 100e6, createOverhead: 0.01, openOverhead: 0.002, measured: true)
        var small = SizeHistogram(), large = SizeHistogram()
        for _ in 0..<5000 { small.add(20_000) }
        large.add(10_000_000_000)
        let slow = SpeedModel.estimate(small, from: p, to: p, sameDisk: false)
        let packed = Diagnosis.archiveSeconds(slow)
        XCTAssertNotNil(packed)
        XCTAssertLessThan(packed ?? .infinity, slow.seconds / 1.5)
        XCTAssertNil(Diagnosis.archiveSeconds(SpeedModel.estimate(large, from: p, to: p, sameDisk: false)), "One large file gains nothing")
        var few = SizeHistogram()
        for _ in 0..<50 { few.add(20_000) }
        XCTAssertNil(Diagnosis.archiveSeconds(SpeedModel.estimate(few, from: p, to: p, sameDisk: false)), "Less than five seconds saved")
    }

    func testFactor() {
        XCTAssertEqual(Fmt.factor(2.04), 2.0.formatted(.number.precision(.fractionLength(1))))
        XCTAssertEqual(Fmt.factor(9.96), "10"); XCTAssertEqual(Fmt.factor(21.4), "21")
        XCTAssertEqual(Fmt.factor(0), "—"); XCTAssertEqual(Fmt.factor(.infinity), "—")
    }

    func testNearlyFull() {
        XCTAssertTrue(volume(available: 99).isNearlyFull); XCTAssertFalse(volume(available: 100).isNearlyFull)
        XCTAssertEqual(volume(available: 250).usedFraction, 0.75)
        XCTAssertEqual(Diagnosis.volume(volume(available: 99), port: nil).last?.kind, .lowSpace)
    }

    func testSmallFilePhases() {
        XCTAssertTrue(Diagnosis.isSmallFilePhase(rate: 5e6, filesPerSecond: 100))
        XCTAssertFalse(Diagnosis.isSmallFilePhase(rate: 500e6, filesPerSecond: 100))
        XCTAssertFalse(Diagnosis.isSmallFilePhase(rate: 500e3, filesPerSecond: 1), "Too few files to tell")
        let samples = [(100e6, 0.0), (500e3, 1.0), (5e6, 100.0), (0, 0)].enumerated().map {
            TransferSample(time: Double($0.offset + 1), rate: $0.element.0, filesPerSecond: $0.element.1)
        }
        XCTAssertEqual(Diagnosis.largeFiles(samples).map(\.rate), [100e6], "For a drop in speed, one small file is enough to leave out")
    }

    func testHalvedSamplesKeepTheTotals() {
        let samples = (1...5).map { TransferSample(time: Double($0), rate: Double($0) * 10, filesPerSecond: Double($0)) }
        let half = samples.halved()
        XCTAssertEqual(half.map(\.time), [2, 4, 5]); XCTAssertEqual(half.map(\.rate), [15, 35, 50])
        XCTAssertEqual(half.map(\.filesPerSecond), [1.5, 3.5, 5])
        XCTAssertEqual([TransferSample]().halved(), [])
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
