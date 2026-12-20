import XCTest

@testable import DiskeedCore

final class NetworkVolumeTests: DiskTestCase {
    private func share(_ path: String) -> VolumeInfo {
        VolumeInfo(
            path: path, name: "Share", kind: .network, fileSystem: "smbfs", total: 1 << 40, available: 1 << 39, blockSize: 1024,
            readOnly: false, bsdName: nil, wholeDisk: nil, model: nil, protocolName: "SMB", link: nil, portKey: nil, usb: nil,
            viaHub: false, uuid: nil)
    }

    func testRecentCostNeedsConsistentSuccessfulTransfersOnTheSameRoute() throws {
        var p = CopyPlan(), result = TransferStatus(), costs = RecentCopyCosts()
        p.sourceVolume = share("/Volumes/Source")
        p.targetVolume = share("/Volumes/Target")
        for _ in 0..<100 { p.histogram.add(4096) }
        let profile = SpeedProfile(read: 100e6, write: 100e6, createOverhead: 0.005, openOverhead: 0, measured: false)
        let base = SpeedModel.estimate(p.histogram, from: profile, to: profile, sameDisk: false)
        result.phase = .finished; result.written = p.totalBytes; result.filesDone = 100; result.copyElapsed = 10
        let date = Date()
        costs.record(p, status: result, estimate: base, date: date)
        XCTAssertNil(costs.perFile(p, date: date))
        result.skipped = 1
        costs.record(p, status: result, estimate: base, date: date)
        XCTAssertNil(costs.perFile(p, date: date))
        result.skipped = 0; result.copyElapsed = 100
        costs.record(p, status: result, estimate: base, date: date)
        XCTAssertNil(costs.perFile(p, date: date))
        result.copyElapsed = 10
        costs.record(p, status: result, estimate: base, date: date)
        let calibrated = SpeedModel.estimate(
            p.histogram, from: profile, to: profile, sameDisk: false,
            recentPerFile: costs.perFile(p, date: date))
        XCTAssertEqual(calibrated.seconds, 10, accuracy: 0.001)
        XCTAssertFalse(calibrated.measured)
        XCTAssertNil(costs.perFile(p, date: date.addingTimeInterval(3601)))
        p.targetVolume = share("/Volumes/Other")
        XCTAssertNil(costs.perFile(p, date: date))
    }

    /// The temporary folder stands in for a share, so this covers the steps for network volumes but not the server.
    func testCopyWithTheStepsForNetworkVolumes() throws {
        try makeTree()
        var p = plan()
        p.targetVolume = share(tmp + "/dst")
        let s = CopyEngine(plan: p, verify: true).run()
        XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.failures, []); XCTAssertEqual(s.metadataWarnings, 0)
        XCTAssertEqual(s.copiedOnServer, 0)
        try assertIdentical(); assertNoParts()
        var st = stat()
        stat(tmp + "/dst/src/sizes/large.bin", &st)
        XCTAssertEqual(st.st_mtimespec.tv_sec, 1_600_000_000)
        stat(tmp + "/dst/src/données/small file.txt", &st)
        XCTAssertEqual(st.st_mode & 0o777, 0o640)

        var again = plan()
        again.targetVolume = share(tmp + "/dst")
        let second = CopyEngine(plan: again).run()
        XCTAssertEqual(second.skipped, second.filesTotal)
    }

    func testSMBQueueKeepsOrderWithinEachParentAcrossWindows() {
        func item(_ path: String) -> CopyItem {
            CopyItem(base: "", relative: path, kind: .file, size: 1, modified: 0)
        }
        var files = ["top", "a/1", "a/2", "b/1", "a/3", "top2"].map(item)
        SMBQueue.interleave(&files) {}
        XCTAssertEqual(files.map(\.relative), ["top", "a/1", "b/1", "top2", "a/2", "a/3"])
        files = (0..<5000).map { item("p\($0 % 3)/\($0)") }
        let original = files.map(\.relative)
        var checks = 0
        SMBQueue.interleave(&files) { checks += 1 }
        XCTAssertEqual(checks, 2)
        for parent in ["p0/", "p1/", "p2/"] {
            XCTAssertEqual(files.map(\.relative).filter { $0.hasPrefix(parent) }, original.filter { $0.hasPrefix(parent) })
        }
    }

    func testSmallSMBTreePreservesDatesPermissionsAndRepeatHandling() throws {
        for i in 0..<24 {
            let path = "src/folder\(i % 4)/file\(i)"
            try write(path, i * 100)
            try fm.setAttributes(
                [.posixPermissions: i == 0 ? 0o440 : 0o640, .modificationDate: Date(timeIntervalSince1970: 1600000000)],
                ofItemAtPath: tmp + "/" + path)
        }
        var p = plan()
        p.targetVolume = share(tmp + "/dst")
        let result = CopyEngine(plan: p, verify: true).run()
        XCTAssertEqual(result.verified, 24)
        XCTAssertEqual(result.metadataWarnings, 0)
        XCTAssertTrue(result.failures.isEmpty)
        for i in 0..<24 {
            var st = stat()
            XCTAssertEqual(stat(tmp + "/dst/src/folder\(i % 4)/file\(i)", &st), 0)
            XCTAssertEqual(st.st_mode & 0o777, i == 0 ? 0o440 : 0o640)
            XCTAssertEqual(st.st_mtimespec.tv_sec, 1600000000)
        }
        XCTAssertEqual(CopyEngine(plan: p).run().skipped, 24)
        assertNoParts()
    }

    func testFlatSMBDepthRespondsToQueueingAndFailures() {
        var depth = SMBDepth()
        depth.observe(seconds: 6, count: 64, latency: 0.7, failures: 0)
        XCTAssertEqual(depth.workers, 10)
        depth.observe(seconds: 7, count: 64, latency: 1, failures: 0)
        XCTAssertEqual(depth.workers, 8)
        depth.observe(seconds: 5, count: 64, latency: 0.6, failures: 0)
        XCTAssertEqual(depth.workers, 10)
        depth.observe(seconds: 0.1, count: 2, latency: 0.01, failures: 0)
        XCTAssertEqual(depth.workers, 10)
        depth.observe(seconds: 5, count: 64, latency: 1, failures: 1)
        depth.observe(seconds: 5, count: 64, latency: 0.05, failures: 0)
        XCTAssertEqual(depth.workers, 5)
        var fast = SMBDepth()
        fast.observe(seconds: 1, count: 64, latency: 0.08, failures: 0)
        XCTAssertEqual(fast.workers, 16)
    }

    func testStagingSkipsSharedDirectoriesAndLeavesUnexpectedItemsAlone() throws {
        let parent = tmp + "/dst"
        XCTAssertEqual(chmod(parent, 0o755), 0)
        XCTAssertTrue(SMBStaging.prepare(in: parent).isEmpty)
        XCTAssertEqual(chmod(parent, 0o700), 0)
        let dirs = SMBStaging.prepare(in: parent)
        XCTAssertEqual(dirs.count, 4)
        let first = try XCTUnwrap(dirs.first)
        let second = dirs[1]
        let item = first.path + "/unexpected"
        try Data([1]).write(to: URL(fileURLWithPath: item))
        try fm.moveItem(atPath: second.path, toPath: second.path + "-saved")
        try fm.createDirectory(atPath: second.path, withIntermediateDirectories: false)
        dirs.forEach { $0.removeIfEmpty() }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: item)), Data([1]))
        XCTAssertTrue(fm.fileExists(atPath: second.path))
        XCTAssertFalse(fm.fileExists(atPath: dirs[2].path))
    }

    func testFlatSMBWindowsVerifyFilesAndPreserveExistingNames() throws {
        for i in 0..<145 { try write("src/item-\(i)", i * 31) }
        var p = plan()
        p.targetVolume = share(tmp + "/dst")
        let first = CopyEngine(plan: p, verify: true).run()
        XCTAssertEqual(first.verified, 145)
        XCTAssertEqual(first.failures, [])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tmp + "/dst/src").count, 145)
        try assertIdentical()
        try write("dst/src/item-0", 3)
        let next = CopyEngine(plan: p, verify: true).run()
        XCTAssertEqual(next.skipped, 144)
        XCTAssertEqual(next.verified, 1)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: tmp + "/dst/src/item-0")).count, 3)
        assertNoParts()
    }

    func testTemporaryNames() {
        XCTAssertTrue(CopyEngine.temporaryName(network: false).hasPrefix("."))
        XCTAssertFalse(CopyEngine.temporaryName(network: true).hasPrefix("."), "Servers refuse attributes for hidden files")
        XCTAssertTrue(CopyEngine.temporaryName(network: true).hasSuffix(CopyEngine.partSuffix))
    }

    func testLostConnectionEndsTheCopy() {
        XCTAssertTrue(CopyEngine.endsCopy(ENOSPC, network: false))
        XCTAssertTrue(CopyEngine.endsCopy(ETIMEDOUT, network: true))
        XCTAssertTrue(CopyEngine.endsCopy(ENOTCONN, network: true))
        XCTAssertFalse(CopyEngine.endsCopy(ETIMEDOUT, network: false), "May be a single file that iCloud does not deliver")
        XCTAssertFalse(CopyEngine.endsCopy(EACCES, network: true))
    }

    func testListedForm() {
        func scalars(_ s: String) -> [UInt32] { s.unicodeScalars.map(\.value) }
        XCTAssertEqual(scalars(listedForm("/caf\u{e9}")), scalars("/cafe\u{301}"))
        XCTAssertEqual(scalars(listedForm("/cafe\u{301}")), scalars("/cafe\u{301}"))
        XCTAssertEqual(scalars(listedForm("/\u{d55c}")), [0x2F, 0x1112, 0x1161, 0x11AB])
        XCTAssertEqual(scalars(listedForm("/\u{f900} \u{540d}")), scalars("/\u{f900} \u{540d}"), "Such characters have no separate accents")
    }

    func testShareIdentity() {
        XCTAssertEqual(VolumeInspector.share("//me@Nas._smb._tcp.local/home"), "//nas._smb._tcp.local/home")
        XCTAssertEqual(VolumeInspector.share("//WORK;me@nas:4450/Home/Sub"), "//nas:4450/Home/Sub")
        XCTAssertEqual(VolumeInspector.share("//nas/home@work"), "//nas/home@work")
        XCTAssertEqual(VolumeInspector.share("nas:/export"), "nas:/export")
        XCTAssertNil(VolumeInspector.share(""))
    }

    func testVolumeBelowPrivate() {
        let v = share("/private/tmp/share")
        XCTAssertEqual(VolumeInspector.volume(for: "/private/tmp/share/a", in: [v])?.path, v.path)
        XCTAssertNil(VolumeInspector.volume(for: "/private/tmp/share2", in: [v]))
    }

    func testCanCreateFiles() throws {
        XCTAssertTrue(canCreateFiles(in: tmp, network: true))
        chmod(tmp + "/dst", 0o500)
        defer { chmod(tmp + "/dst", 0o700) }
        XCTAssertFalse(canCreateFiles(in: tmp + "/dst", network: false))
        XCTAssertFalse(canCreateFiles(in: tmp + "/dst", network: true))
    }

    func testServerCopyNeedsOneShare() {
        let a = share("/Volumes/A"), b = share("/Volumes/B")
        XCTAssertFalse(ServerCopy.isAvailable(from: a, to: b, tmp))
        XCTAssertFalse(ServerCopy.isAvailable(from: nil, to: a, tmp))
        XCTAssertFalse(ServerCopy.isAvailable(from: a, to: a, tmp), "The local disk behind the path does not offer it")
    }

    func testServerCopyIsNotJudgedByTheBenchmark() {
        var plan = CopyPlan(), s = TransferStatus()
        plan.histogram.add(1 << 30)
        s.phase = .finished; s.written = 1 << 30; s.copyElapsed = 2; s.filesDone = 1; s.copiedOnServer = 1
        let p = SpeedProfile(read: 50e6, write: 50e6, createOverhead: 0, openOverhead: 0, measured: true)
        let e = SpeedModel.estimate(plan.histogram, from: p, to: p, sameDisk: false)
        XCTAssertEqual(Diagnosis.transfer(.init(plan: plan, estimate: e, status: s)).map(\.kind), [.copiedOnServer])
        s.filesDone = 2
        XCTAssertNotEqual(Diagnosis.transfer(.init(plan: plan, estimate: e, status: s)).first?.kind, .copiedOnServer)
    }

    /// The size in a plan must match `stat`. Otherwise a repeated copy does not recognize the file.
    func testResourceForkIsNotPartOfTheSize() throws {
        try write("src/folder/fork", 10)
        XCTAssertEqual(setxattr(tmp + "/src/folder/fork", "com.apple.ResourceFork", [UInt8](repeating: 1, count: 5000), 5000, 0, 0), 0)
        XCTAssertEqual(plan().files.map(\.size), [10])
        CopyEngine(plan: plan()).run()
        XCTAssertEqual(CopyEngine(plan: plan()).run().skipped, 1)
    }
}
