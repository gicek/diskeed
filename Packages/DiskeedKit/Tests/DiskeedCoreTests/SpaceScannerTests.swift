import XCTest
@testable import DiskeedCore

final class SpaceScannerTests: DiskTestCase {
    private func scanner() -> SpaceScanner { SpaceScanner(root: tmp + "/src", caches: URL(fileURLWithPath: tmp + "/caches"))! }

    func testScanMatchesDuWithHardLinks() throws {
        try makeTree()
        link(tmp + "/src/sizes/large.bin", tmp + "/src/données/hard link")
        link(tmp + "/src/sizes/large.bin", tmp + "/src/sizes/hard link 2")
        let s = scanner()
        XCTAssertTrue(s.scan())
        XCTAssertEqual(s.progress.allocated, du(tmp + "/src"))
    }

    func testLiveUpdatesAndCache() throws {
        try makeTree()
        let s = scanner()
        XCTAssertTrue(s.scan())
        try write("src/new/deep/x.bin", 30 << 20)
        try fm.removeItem(atPath: tmp + "/src/many")
        let want = du(tmp + "/src")
        let end = Date().addingTimeInterval(15)
        while s.progress.allocated != want, Date() < end { usleep(100_000) }
        XCTAssertEqual(s.progress.allocated, want)
        XCTAssertEqual(s.largestFiles().first?.name, "x.bin")

        XCTAssertTrue(s.save()); s.stopWatching()
        try write("src/added offline.bin", 5 << 20)
        let want2 = du(tmp + "/src")
        let t = scanner()
        XCTAssertTrue(t.load(), "The saved scan loads")
        let end2 = Date().addingTimeInterval(15)
        while t.progress.allocated != want2, Date() < end2 { usleep(100_000) }
        XCTAssertEqual(t.progress.allocated, want2, "Changes made while not watching are included")
    }

    func testCorruptCacheIsRejected() throws {
        try write("src/a", 10)
        let s = scanner(), url = s.cacheURL
        XCTAssertTrue(s.scan()); usleep(1_500_000); s.save()
        let d = try Data(contentsOf: url)
        for n in [0, 8, d.count / 2, d.count - 1] {
            try d.prefix(n).write(to: url)
            XCTAssertFalse(scanner().load())
        }
    }

    func testCancelledScannerDoesNotStart() throws {
        try makeTree()
        let s = scanner()
        XCTAssertTrue(s.scan())
        s.save()
        for start in [{ $0.scan() }, { $0.load() }] as [(SpaceScanner) -> Bool] {
            let t = scanner()
            t.cancel()
            XCTAssertFalse(start(t))
        }
    }

    /// Removing the first, a middle and the last folder must not lose the others.
    func testRemovedFoldersLeaveTheirSiblings() throws {
        for i in 0..<600 { try write("src/\(i)/file", 5000) }
        let s = scanner()
        XCTAssertTrue(s.scan())
        for i in [0, 299, 300, 599] { try fm.removeItem(atPath: tmp + "/src/\(i)") }
        waitUntil { s.progress.directories == 596 }
        XCTAssertEqual(Set(s.subdirectories(s.root).map(\.name)), Set((0..<600).map(String.init)).subtracting(["0", "299", "300", "599"]))
        XCTAssertEqual(s.progress.files, 596)
        XCTAssertTrue(s.save())
        let t = scanner()
        XCTAssertTrue(t.load())
        XCTAssertEqual(t.progress.directories, 596); XCTAssertEqual(t.progress.allocated, s.progress.allocated)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tmp + "/caches").count, 1, "No temporary file is left")
    }
}
