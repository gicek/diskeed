import XCTest

@testable import DiskeedCore

final class StorageTests: DiskTestCase {
    /// Only what a benchmark left behind long ago is removed. Another benchmark may be writing to a recent folder.
    func testRulesOfWhatIsWorthShowing() {
        XCTAssertNil(BreakdownPolicy.uncounted(used: 50_000_000_000, counted: 49_500_000_000))
        XCTAssertEqual(BreakdownPolicy.uncounted(used: 50_000_000_000, counted: 40_000_000_000), 10_000_000_000)
        XCTAssertNil(BreakdownPolicy.uncounted(used: 1, counted: 5), "A scan that found more than is used")
        var s = FolderSummary()
        s.files = 10; s.allocated = 1000; s.kinds[FolderSummary.Kind.image.rawValue] = 100; s.kinds[FolderSummary.Kind.other.rawValue] = 900
        XCTAssertTrue(s.showsKinds)
        s.kinds[FolderSummary.Kind.image.rawValue] = 10; s.kinds[FolderSummary.Kind.other.rawValue] = 990
        XCTAssertFalse(s.showsKinds, "Almost everything is of an unknown type")
        s.files = 1; s.kinds[FolderSummary.Kind.other.rawValue] = 0
        XCTAssertFalse(s.showsKinds, "One file has one type")
    }

    func testBenchmarkRefusesWhatItCannotTestAndLeavesNothing() throws {
        try fm.createDirectory(atPath: tmp + "/disk", withIntermediateDirectories: true)
        func volume(available: Int64, readOnly: Bool = false) -> VolumeInfo {
            VolumeInfo(
                path: tmp + "/disk", name: "X", kind: .external, fileSystem: FileSystem.apfs, total: 1 << 40, available: available,
                blockSize: 4096, readOnly: readOnly, bsdName: nil, wholeDisk: nil, model: nil, protocolName: "", link: nil,
                portKey: nil, usb: nil, viaHub: false, uuid: nil)
        }
        func failure(_ b: Benchmark) -> BenchmarkError? {
            do { _ = try b.run() } catch { return error as? BenchmarkError }
            return nil
        }
        if case .readOnly = failure(Benchmark(volume: volume(available: 1 << 40, readOnly: true), size: 1 << 20) { _ in }) {
        } else {
            XCTFail("A disk that cannot be written to")
        }
        // The test file, the small files and a reserve of 2 GB must fit.
        if case .noSpace(let need) = failure(Benchmark(volume: volume(available: 2 << 30), size: 1 << 20) { _ in }) {
            XCTAssertEqual(need, (1 << 20) + (64 << 20) + (2 << 30))
        } else {
            XCTFail("Too little free space")
        }
        let cancelled = Benchmark(volume: volume(available: 1 << 40), size: 1 << 20) { _ in }
        cancelled.cancel()
        if case .cancelled = failure(cancelled) {} else { XCTFail("Cancelled before the start") }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tmp + "/disk"), [], "No folder of a benchmark stays")
    }

    func testActiveAndUnmarkedBenchmarksSurviveCleanup() throws {
        let base = tmp + "/dst", active = base + "/" + Benchmark.folderPrefix + UUID().uuidString
        let unknown = base + "/" + Benchmark.folderPrefix + UUID().uuidString
        for path in [active, unknown] { try fm.createDirectory(atPath: path, withIntermediateDirectories: false) }
        let fd = try XCTUnwrap(Benchmark.marker(in: active, create: true))
        defer { close(fd) }
        Benchmark.removeStale(in: base, now: Date().addingTimeInterval(7200))
        XCTAssertTrue(fm.fileExists(atPath: active))
        XCTAssertTrue(fm.fileExists(atPath: unknown))
    }

    func testQueuedExportsKeepOrderAndIgnoreLateWrites() throws {
        var exports = ChecksumExports()
        let folder = URL(fileURLWithPath: tmp)
        let first = exports.begin(source: folder.appendingPathComponent("a"), destination: folder)
        let second = exports.begin(source: folder.appendingPathComponent("b"), destination: folder)
        XCTAssertTrue(exports.finish(second))
        XCTAssertTrue(exports.finish(first))
        XCTAssertEqual(exports.available.map(\.id), [first, second])
        let last = exports.begin(source: folder, destination: folder)
        XCTAssertEqual(exports.reset(), [first, second, last])
        XCTAssertFalse(exports.finish(last))
        XCTAssertTrue(exports.available.isEmpty)
    }

    func testRemovesOnlyOldBenchmarkFolders() throws {
        let old = Benchmark.folderPrefix + UUID().uuidString, recent = Benchmark.folderPrefix + UUID().uuidString
        for n in [old, recent, Benchmark.folderPrefix + "mine"] { try write("dst/\(n)/test.bin", 10) }
        close(try XCTUnwrap(Benchmark.marker(in: tmp + "/dst/" + old, create: true)))
        let past = Date().addingTimeInterval(-2 * Benchmark.staleAge)
        for p in ["/dst/\(old)", "/dst/\(old)/test.bin", "/dst/\(old)/.diskeed-owner"] {
            try fm.setAttributes([.modificationDate: past], ofItemAtPath: tmp + p)
        }
        Benchmark.removeStale(in: tmp + "/dst")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tmp + "/dst").sorted(), [Benchmark.folderPrefix + "mine", recent].sorted())
    }

    /// A long name makes the record of a folder as long as the record of a file, which has more fields.
    func testFolderWithLongNameIsNotReadAsFile() throws {
        let long = String(repeating: "n", count: 200)
        try write("src/\(long)/a", 10); try write("src/file", 3000)
        let entries = try BulkReader().list(tmp + "/src")
        let folder = try XCTUnwrap(entries.first { $0.name == long })
        XCTAssertEqual(folder.kind, .directory); XCTAssertEqual(folder.links, 1); XCTAssertEqual(folder.logical, 0)
        XCTAssertEqual(entries.first { $0.name == "file" }?.logical, 3000)
    }

    private func kinds(_ values: [FolderSummary.Kind: Int64]) -> [Int64] { FolderSummary.Kind.allCases.map { values[$0] ?? 0 } }

    func testCountsAgainAfterNotableChange() {
        func should(
            used: Int64 = 100_000_000_000, total: Int64 = 1_000_000_000_000, last: BreakdownPolicy.Count?, tried: TimeInterval? = nil,
            canReadAll: Bool = true, lowPower: Bool = false
        ) -> Bool {
            BreakdownPolicy.shouldCount(
                used: used, total: total, last: last, sinceLastTry: tried, canReadAll: canReadAll, lowPower: lowPower)
        }
        let recent = BreakdownPolicy.Count(used: 100_000_000_000, age: 60, complete: true)
        XCTAssertTrue(should(last: nil))
        XCTAssertFalse(should(last: recent))
        XCTAssertFalse(should(last: nil, lowPower: true))
        XCTAssertFalse(should(last: nil, tried: 60), "an attempt is not repeated right away")
        XCTAssertTrue(should(last: nil, tried: BreakdownPolicy.retryInterval))
        // 1% of 1 TB is 10 GB, which is more than the fixed 5 GB.
        XCTAssertFalse(should(used: 109_000_000_000, last: recent))
        XCTAssertTrue(should(used: 110_000_000_000, last: recent))
        XCTAssertTrue(should(used: 90_000_000_000, last: recent))
        XCTAssertTrue(should(used: 106_000_000_000, total: 64_000_000_000, last: recent), "5 GB on a small disk")
        XCTAssertTrue(should(last: .init(used: 100_000_000_000, age: BreakdownPolicy.maximumAge, complete: true)))
        let partial = BreakdownPolicy.Count(used: 100_000_000_000, age: 60, complete: false)
        XCTAssertTrue(should(last: partial), "access was granted since")
        XCTAssertFalse(should(last: partial, canReadAll: false))
    }

    func testPathsOfAVolume() {
        XCTAssertTrue(DataVolume.isInside("/Volumes/Disk", mountPoint: "/Volumes/Disk"))
        XCTAssertTrue(DataVolume.isInside("/Volumes/Disk/Photos", mountPoint: "/Volumes/Disk"))
        XCTAssertFalse(DataVolume.isInside("/Volumes/Disk 2/Photos", mountPoint: "/Volumes/Disk"))
        XCTAssertFalse(DataVolume.isInside("/Users", mountPoint: "/"), "the startup volume is never ejected")
    }

    func testSharesAddUpToUsedSpace() {
        let counted = kinds([.image: 300, .video: 500])
        for (startup, rest) in [(true, FolderSummary.Kind.system), (false, .other)] {
            let s = KindShare.all(counted, used: 1000, isStartup: startup)
            XCTAssertEqual(s.map(\.bytes), [500, 300, 200])
            XCTAssertEqual(s.last?.kind, rest)
        }
        // Clones count several times.
        let scaled = KindShare.all(kinds([.image: 1000, .video: 1000, .audio: 1000]), used: 1000, isStartup: true)
        XCTAssertEqual(scaled.reduce(0) { $0 + $1.bytes }, 1000)
        XCTAssertFalse(scaled.contains { $0.kind == .system })
    }

    func testSmallSharesJoinOther() {
        let merged = KindShare.merged(KindShare.all(kinds([.video: 980, .image: 5, .audio: 5, .other: 10])), of: 1000)
        XCTAssertEqual(merged, [KindShare(kind: .video, bytes: 980), KindShare(kind: .other, bytes: 20)])
    }

    func testTreemapFillsItsBounds() {
        let bounds = CGRect(x: 10, y: 20, width: 300, height: 200), values: [Double] = [50, 25, 12, 8, 4, 1]
        let tiles = Treemap.squarify(values, bounds)
        XCTAssertEqual(tiles.count, values.count)
        for (tile, value) in zip(tiles, values) {
            XCTAssertEqual(tile.width * tile.height, value / 100 * 60_000, accuracy: 0.01)
            XCTAssertTrue(bounds.insetBy(dx: -0.01, dy: -0.01).contains(tile))
        }
        XCTAssertEqual(Treemap.squarify([], bounds), [])
        XCTAssertEqual(Treemap.squarify([1], .zero), [])
    }

    func testStartupDiskPaths() {
        XCTAssertEqual(DataVolume.scanRoot("/"), DataVolume.path)
        XCTAssertEqual(DataVolume.scanRoot("/Volumes/X"), "/Volumes/X")
        XCTAssertEqual(DataVolume.display(DataVolume.path), "/")
        XCTAssertEqual(DataVolume.display(DataVolume.path + "/Users"), "/Users")
        XCTAssertEqual(DataVolume.display(DataVolume.path + "2"), DataVolume.path + "2")
    }

    func testBenchmarkHistory() {
        let folder = URL(fileURLWithPath: tmp)
        var history = BenchmarkHistory(folder: folder), result = BenchmarkResult()
        result.seqRead = 5
        for _ in 0..<205 {
            result.id = UUID()
            history.add(result)
        }
        history.remove(result.id)
        let saved = BenchmarkHistory(folder: folder).results
        XCTAssertEqual(saved, history.results)
        XCTAssertEqual(saved.count, 199)
        XCTAssertEqual(saved.last?.seqRead, 5)
    }

    func testDamagedFileIsSetAside() throws {
        let folder = URL(fileURLWithPath: tmp)
        try Data("damaged".utf8).write(to: folder.appendingPathComponent("x.json"))
        XCTAssertNil(AppFiles.load([Int].self, "x.json", in: folder))
        AppFiles.save([1], "x.json", in: folder)
        XCTAssertEqual(AppFiles.load([Int].self, "x.json", in: folder), [1])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("x.json.damaged"), encoding: .utf8), "damaged")
    }
}
