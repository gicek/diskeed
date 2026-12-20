import DriveHealth
import XCTest

@testable import DiskeedCore

final class StorageSafetyTests: DiskTestCase {
    func testSameMetadataDifferentBytesAndNumberedRetry() throws {
        try write("src/log", 1048577)
        try fm.createDirectory(atPath: tmp + "/dst/src", withIntermediateDirectories: true)
        let original = tmp + "/src/log", other = tmp + "/dst/src/log"
        try fm.copyItem(atPath: original, toPath: other)
        var bytes = try Data(contentsOf: URL(fileURLWithPath: other))
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: URL(fileURLWithPath: other))
        for path in [original, other] {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1700000000)], ofItemAtPath: path)
        }
        let first = CopyEngine(plan: plan(), verify: true).run()
        XCTAssertEqual(first.verified, 1)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: other)), bytes)
        XCTAssertTrue(fm.contentsEqual(atPath: original, andPath: other + " 2"))
        XCTAssertEqual(CopyEngine(plan: plan()).run().skipped, 1)
    }

    func testLockedReservationPreservesExistingTarget() throws {
        try write("dst/staging", 101)
        let target = tmp + "/dst/final"
        try CopyEngine.reserveAndPublish(tmp + "/dst/staging", to: target, network: true)
        try write("dst/other", 5)
        XCTAssertThrowsError(try CopyEngine.reserveAndPublish(tmp + "/dst/other", to: target, network: true))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: target)).count, 101)
    }

    func testSharedClaimsIncludeUncreatedNamesInEitherUnicodeForm() throws {
        let dir = URL(fileURLWithPath: tmp + "/claims")
        let reader = try PathAccess.acquire([tmp + "/src/caf\u{e9}"], deleting: false, directory: dir)
        defer { reader.release() }
        XCTAssertThrowsError(try PathAccess.acquire([tmp + "/src/cafe\u{301}"], deleting: true, directory: dir))
    }

    func testReservationMustStillBeEmpty() throws {
        let path = tmp + "/dst/held"
        let fd = open(path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        XCTAssertTrue(matchesSingleFile(fd, path, requireEmpty: true))
        XCTAssertEqual(ftruncate(fd, 1), 0)
        XCTAssertFalse(matchesSingleFile(fd, path, requireEmpty: true))
    }

    func testSharedClaimsReleaseAndRecovery() throws {
        let dir = URL(fileURLWithPath: tmp + "/claims")
        let reader = try PathAccess.acquire([tmp + "/src"], deleting: false, directory: dir)
        let file = try XCTUnwrap(fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
        let claim = try Data(contentsOf: file)
        XCTAssertFalse(String(decoding: claim, as: UTF8.self).contains(tmp))
        XCTAssertThrowsError(try PathAccess.acquire([tmp + "/src/file"], deleting: true, directory: dir))
        reader.release()
        try claim.write(to: file)
        let d = try PathAccess.acquire([tmp + "/src/file"], deleting: true, directory: dir)
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        XCTAssertThrowsError(try PathAccess.acquire([tmp + "/src"], deleting: false, directory: dir))
        d.release()
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path), [])
    }

    func testBoundedWorkerSelection() {
        var local = WorkerPolicy(network: false, rotational: false, sameDisk: false)
        local.observe(seconds: 1, files: 128, bytes: 128000, failures: 0)
        local.observe(seconds: 2, files: 128, bytes: 128000, failures: 0)
        XCTAssertEqual(local.workers, 8)
        var network = WorkerPolicy(network: true, rotational: false, sameDisk: false)
        network.observe(seconds: 2, files: 48, bytes: 4096, failures: 0)
        network.observe(seconds: 1, files: 48, bytes: 4096, failures: 0)
        XCTAssertEqual(network.workers, 16)
        var failing = WorkerPolicy(network: true, rotational: false, sameDisk: false)
        failing.observe(seconds: 1, files: 48, bytes: 0, failures: 1)
        XCTAssertEqual(failing.workers, 6)
        XCTAssertEqual(WorkerPolicy(network: false, rotational: true, sameDisk: true).workers, 1)
    }

    func testCacheCliffAndRollingRate() throws {
        var b = BenchmarkResult()
        b.seqRead = 2e9; b.seqWrite = 1e9
        b.sustained = Array(repeating: 1e9, count: 20) + Array(repeating: 2e8, count: 20)
        var h = SizeHistogram()
        h.add(12_000_000_000)
        let e = SpeedModel.estimate(h, from: b.profile, to: b.profile, sameDisk: false)
        XCTAssertEqual(e.seconds, 20, accuracy: 0.001)
        var s = TransferStatus()
        s.bytesTotal = 12_000_000_000; s.currentSize = s.bytesTotal; s.copyElapsed = 8
        s.samples = [2e8, 2e8, 2e8, 2e8, 1e9].map { TransferSample(time: 1, rate: $0, filesPerSecond: 0) }
        s.rate = 1e9
        XCTAssertEqual(try XCTUnwrap(s.remaining(e)), 60, accuracy: 0.01)
    }

    func testMissingAndInvalidHealthFields() {
        let h = IOHealth(["Errors (Read)": 0, "Errors (Write)": -1, "Retries (Read)": true])
        XCTAssertEqual(h.readErrors, 0)
        XCTAssertNil(h.writeErrors); XCTAssertNil(h.readRetries); XCTAssertNil(h.writeRetries)
        var log = DriveLog()
        XCTAssertNil(NVMeHealth(log))
        log.kelvin = 310; log.spare = 255; log.used = 103
        log.writtenValid = true; log.writtenUnits = .max
        XCTAssertNil(NVMeHealth(log)?.written); XCTAssertNil(NVMeHealth(log)?.spare)
        log.writtenUnits = 2
        let smart = NVMeHealth(log)
        XCTAssertEqual(smart?.celsius, 37); XCTAssertEqual(smart?.written, 1024000)
        XCTAssertEqual(smart?.used, 103); XCTAssertNil(smart?.mediaErrors)
    }
}
