import XCTest
@testable import DiskeedCore

final class SpeedModelTests: XCTestCase {
    func testEstimate() {
        var h = SizeHistogram()
        for _ in 0..<10_000 { h.add(10_000) }
        h.add(1_000_000_000)
        let p = SpeedProfile(read: 1e9, write: 1e9, createOverhead: 1e-3, openOverhead: 0, measured: true, mediumWrite: 1e9)
        let e = SpeedModel.estimate(h, from: p, to: p, sameDisk: false)
        XCTAssertEqual(e.seconds, 11.1, accuracy: 0.01)
        XCTAssertGreaterThan(e.smallFileShare, 0.9)
        XCTAssertEqual(SpeedModel.estimate(h, from: p, to: p, sameDisk: true).bandwidth, 5e8, accuracy: 1)
    }

    func testCacheCliff() {
        let s = [Double](repeating: 900e6, count: 20) + [Double](repeating: 200e6, count: 20)
        XCTAssertEqual(CacheCliff(s)!.bytes, 9e9, accuracy: 5e8)
        XCTAssertNil(CacheCliff([Double](repeating: 5e8, count: 40)))
    }

    func testFormatting() {
        XCTAssertEqual(Fmt.bytes(0), "0 B"); XCTAssertEqual(Fmt.bytes(999_999), "1.00 MB")
        XCTAssertEqual(Fmt.bytesParts(-1_500_000).value, "-1.50"); XCTAssertEqual(Fmt.bytesParts(-1_500_000).unit, "MB")
        XCTAssertEqual(Fmt.blockSize(4096), "4 KB"); XCTAssertEqual(Fmt.blockSize(1 << 20), "1 MB")
        // Every number with decimals is written as in the region of the user, and a rate never shows "1000".
        let point = Locale.current.decimalSeparator ?? "."
        XCTAssertEqual(Fmt.decimal(1.25, 1), "1\(point)2"); XCTAssertEqual(Fmt.bytes(1_500_000), "1\(point)50 MB")
        XCTAssertEqual(Fmt.rate(999_600), "1\(point)0 MB/s"); XCTAssertEqual(Fmt.rate(150e6), "150 MB/s")
        XCTAssertEqual(Fmt.rate(2.5e9), "2\(point)50 GB/s"); XCTAssertEqual(Fmt.rate(100), "0 KB/s")
        XCTAssertEqual(Fmt.steadyRate(1.2e9), "1\(point)2 GB/s"); XCTAssertEqual(Fmt.steadyRate(40_000), "0 MB/s")
        XCTAssertEqual(Fmt.bits(10e9), "10 Gbps"); XCTAssertEqual(Fmt.bits(2.5e9), "2\(point)5 Gbps");
        XCTAssertEqual(Fmt.bits(480e6), "480 Mbps")
        XCTAssertEqual(Fmt.blockSize(512), "512 B"); XCTAssertEqual(Fmt.blockSize(0), "0 B")
        XCTAssertEqual(Fmt.steadyRate(0), "0 MB/s"); XCTAssertEqual(Fmt.steadyRate(400_000), "0.4 MB/s")
        XCTAssertEqual(Fmt.steadyRate(123e6), "123 MB/s"); XCTAssertEqual(Fmt.steadyRate(2.5e9), "2.5 GB/s")
        XCTAssertEqual(Fmt.steadyRate(.nan), "0 MB/s")
        XCTAssertEqual(Fmt.rate(1.5e9), "1.50 GB/s"); XCTAssertEqual(Fmt.rate(.nan), "0 KB/s")
    }

    /// From a real transfer: 180 GB of large files, then 120,000 small ones. This is not a full cache.
    func testSmallFilePhaseIsNotCacheCliff() {
        var s = (0..<520).map { TransferSample(time: Double($0) / 2, rate: 650e6, filesPerSecond: 120) }
        s += (520..<980).map { TransferSample(time: Double($0) / 2, rate: 18.6e6, filesPerSecond: 560) }
        XCTAssertNil(CacheCliff(Diagnosis.largeFiles(s)))
        let real = (0..<100).map { TransferSample(time: Double($0) / 2, rate: $0 < 50 ? 900e6 : 200e6, filesPerSecond: 0) }
        XCTAssertNotNil(CacheCliff(Diagnosis.largeFiles(real)))
    }

    /// A long copy keeps fewer samples from its beginning, so each one counts with its duration.
    func testCacheCliffWithThinnedSamples() throws {
        var s = (1...20).map { TransferSample(time: Double($0) * 2, rate: 1e9, filesPerSecond: 0) }
        s += (1...20).map { TransferSample(time: 40 + Double($0) / 2, rate: 2e8, filesPerSecond: 0) }
        let cliff = try XCTUnwrap(CacheCliff(Diagnosis.largeFiles(s)))
        XCTAssertEqual(cliff.bytes, 40e9, accuracy: 1)
        XCTAssertEqual(cliff.after, 2e8, accuracy: 1)
    }

    private func status(bytesDone: Int64, filesDone: Int) -> (TransferStatus, TransferEstimate) {
        var h = SizeHistogram()
        h.add(1_000_000_000)
        for _ in 0..<999 { h.add(1000) }
        let p = SpeedProfile(read: 1e9, write: 1e9, createOverhead: 0.009, openOverhead: 0, measured: true, mediumWrite: 1e9)
        var s = TransferStatus()
        s.bytesTotal = h.totalBytes
        s.filesTotal = h.totalCount
        s.bytesDone = bytesDone
        s.filesDone = filesDone
        return (s, SpeedModel.estimate(h, from: p, to: p, sameDisk: false))
    }

    func testProgressFollowsTime() {
        // Almost all data is copied, but nearly all of the time is still ahead.
        var (s, e) = status(bytesDone: 1_000_000_000, filesDone: 1)
        XCTAssertLessThan(s.fraction(e), 0.15)
        XCTAssertGreaterThan(s.fraction(nil), 0.99)
        s.phase = .finished
        XCTAssertGreaterThan(s.fraction(e), 0.99)
        s.phase = .verifying
        s.written = 100
        s.verifyBytes = 25
        XCTAssertEqual(s.fraction(e), 0.25)
    }

    /// Files of a few megabytes are slower than large ones. A copy of large files alone must not wait at zero for that.
    func testProgressOfLargeFilesStartsAtOnce() {
        var h = SizeHistogram()
        for _ in 0..<10 { h.add(10_000_000_000) }
        for _ in 0..<100 { h.add(2_000_000) }
        let p = SpeedProfile(read: 5e9, write: 1e9, createOverhead: 0, openOverhead: 0, measured: false)
        let e = SpeedModel.estimate(h, from: p, to: p, sameDisk: false)
        XCTAssertEqual(e.seconds, 100 + 0.2 / 0.7, accuracy: 0.001)
        var s = TransferStatus()
        s.phase = .copying; s.bytesTotal = h.totalBytes; s.filesTotal = h.totalCount
        XCTAssertEqual(s.fraction(e), 0, accuracy: 1e-9)
        // The small files are done, and a tenth of the large ones.
        s.bytesDone = 200_000_000 + 10_000_000_000; s.filesDone = 101
        XCTAssertEqual(s.fraction(e), (0.2 / 0.7 + 10) / e.seconds, accuracy: 1e-6)
        s.bytesDone = h.totalBytes - 5_000_000_000
        XCTAssertEqual(s.fraction(e), 1 - 5 / e.seconds, accuracy: 1e-6)
    }

    /// On exFAT, creating thousands of folders takes a good part of the copy, so it must not stay at zero meanwhile.
    func testProgressCountsFolders() throws {
        var h = SizeHistogram()
        for _ in 0..<1000 { h.add(0) }
        let p = SpeedProfile(read: 1e9, write: 1e9, createOverhead: 0.01, openOverhead: 0, measured: true)
        let e = SpeedModel.estimate(h, folders: 1000, from: p, to: p, sameDisk: false)
        XCTAssertEqual(e.seconds, 20, accuracy: 1e-6)
        var s = TransferStatus()
        s.phase = .preparing
        XCTAssertEqual(s.fraction(e), 0)
        s.filesTotal = 1000; s.foldersTotal = 1000; s.foldersDone = 500; s.copyElapsed = 10
        XCTAssertEqual(s.fraction(e), 0.25, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(s.remaining(e)), 30, accuracy: 1e-6, "Twice as slow as expected")
        s.foldersDone = 1000; s.phase = .copying
        XCTAssertEqual(s.fraction(e), 0.5, accuracy: 1e-6)
        s.filesDone = 1000
        XCTAssertEqual(s.fraction(e), 0.99, accuracy: 1e-6)
    }

    func testRemainingTimeFollowsActualSpeed() throws {
        var (s, e) = status(bytesDone: 1_000_000_000, filesDone: 1)
        XCTAssertNil(s.remaining(e), "Too early for an estimate")
        // The first part took three times as long as expected.
        s.copyElapsed = 3 * 1.009
        XCTAssertEqual(try XCTUnwrap(s.remaining(e)), 3 * 999 * 0.009, accuracy: 0.1)
        s.phase = .flushing
        XCTAssertNil(s.remaining(e))
    }

    func testAxisTicks() {
        XCTAssertEqual(AxisTicks.values(upTo: 11.5, count: 3), [0, 5, 10])
        XCTAssertEqual(AxisTicks.values(upTo: 100, count: 4), [0, 50, 100])
        XCTAssertEqual(AxisTicks.values(upTo: 60, count: 6), [0, 10, 20, 30, 40, 50, 60])
        XCTAssertEqual(AxisTicks.values(upTo: 0, count: 3), [0])
    }
}
