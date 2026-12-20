import AppKit
import XCTest
@testable import DiskeedCore

final class FinderCopyTests: DiskTestCase {
    func testOriginalsOfACopy() {
        var c = FinderCopy(destination: "/Volumes/X/Backup")
        c.names = ["Photos", "notes.txt"]
        XCTAssertNil(c.originals, "Finder did not show a source")
        c.sourceFile = "/Users/me/Pictures/Photos/2024/a.jpg"
        XCTAssertEqual(c.originals, ["/Users/me/Pictures/Photos", "/Users/me/Pictures/notes.txt"])
        c.sourceFile = "/Users/me/Pictures/notes.txt"
        XCTAssertEqual(c.originals?.first, "/Users/me/Pictures/Photos")
        c.sourceFile = "/Users/me/Elsewhere/b.jpg"
        XCTAssertNil(c.originals, "The file belongs to none of the items")
        // A folder inside the item has the name of the item. Only the copy tells which of them was chosen.
        c.names = ["data"]; c.sourceFile = "/src/data/data/f.bin"
        XCTAssertEqual(c.originals { $0 == "/Volumes/X/Backup/data/data/f.bin" }, ["/src/data"])
        XCTAssertEqual(c.originals { $0 == "/Volumes/X/Backup/data/f.bin" }, ["/src/data/data"])
        XCTAssertNil(c.originals { _ in false }, "Not known without the copy")
        c.names = []
        XCTAssertNil(c.originals)
    }

    func testFoldersOfNewItemsAreHandedOnOnce() {
        var interest = FolderInterest()
        XCTAssertEqual(
            interest.take(["/Users/a/Downloads/new"], at: 100), ["/Users", "/Users/a", "/Users/a/Downloads", "/Users/a/Downloads/new"])
        XCTAssertEqual(interest.take(["/Users/a/Downloads/new"], at: 101), [], "A busy folder gives no work for each of its events")
        XCTAssertEqual(interest.take(["/Users/a/Downloads/new/sub"], at: 102), ["/Users/a/Downloads/new/sub"], "Only what is new")
        let again = interest.take(["/Users/a/Downloads/new"], at: 100 + FolderInterest.repeatInterval)
        XCTAssertEqual(again.last, "/Users/a/Downloads/new", "Again in time, which keeps the subscription")
        interest.forget("/Users/a/Downloads/new")
        XCTAssertEqual(interest.take(["/Users/a/Downloads/new"], at: 100 + FolderInterest.repeatInterval + 1), ["/Users/a/Downloads/new"])
        XCTAssertEqual(interest.take(["", "/"], at: 200), [], "Nothing lies above the root")

        // Shallow folders come first, and one batch of events adds a limited number.
        var busy = FolderInterest()
        let many = Set((0..<100).map { "/Volumes/X/deep/folder\($0)" } + ["/Volumes/X/top"])
        let taken = busy.take(many, at: 0)
        XCTAssertEqual(taken.count, FolderInterest.foldersPerBatch + 3, "With the three folders above them")
        XCTAssertEqual(Array(taken.prefix(3)), ["/Volumes", "/Volumes/X", "/Volumes/X/top"])
    }

    func testFolderAndSidecarOfAPath() {
        func split(_ p: String) -> String { String(FolderInterest.split(p).folder) }
        XCTAssertEqual(split("/a/b/c.txt"), "/a/b"); XCTAssertEqual(split("/a"), "/");
        XCTAssertEqual(split("/a/\u{6587}\u{4EF6}/\u{E9}.txt"), "/a/\u{6587}\u{4EF6}")
        XCTAssertEqual(split("name"), "")
        XCTAssertTrue(FolderInterest.split("/a/._c.txt").isSidecar); XCTAssertFalse(FolderInterest.split("/a/.hidden").isSidecar)
        XCTAssertFalse(FolderInterest.split("/._a/c.txt").isSidecar, "Only the name of the item counts")
        XCTAssertEqual(FolderInterest.parent("/a/b"), "/a")
    }

    func testOnlyCopiesThatTakeTimeAreRecorded() {
        var c = FinderCopy(destination: "/Volumes/X")
        c.itemsTotal = 3; c.elapsed = 1.9
        XCTAssertFalse(c.isWorthRecording)
        c.elapsed = 2
        XCTAssertTrue(c.isWorthRecording)
        c.itemsTotal = 0
        XCTAssertFalse(c.isWorthRecording)
    }

    /// Values of a real Finder copy of 1500 files with 20000 bytes each and one folder.
    func testFinderItemWeight() {
        XCTAssertEqual(FinderWatcher.dataBytes(79_184_768, items: 1501), 30_000_000)
        XCTAssertEqual(FinderWatcher.dataBytes(6_291_554_304, items: 3), 6_291_456_000)
        XCTAssertEqual(FinderWatcher.dataBytes(-1, items: -1), 0)
    }

    func testFinderHistogramCompletion() {
        var seen = SizeHistogram(); seen.add(20_000)
        let h = FinderWatcher.complete(seen, files: 11, bytes: 220_000)
        XCTAssertEqual(h.totalCount, 11); XCTAssertEqual(h.totalBytes, 220_000)
        // All files were seen but data is missing, so it belongs to the largest file.
        seen.add(100 << 20)
        let g = FinderWatcher.complete(seen, files: 2, bytes: 3_000_020_000)
        XCTAssertEqual(g.counts, [0, 1, 0, 0, 1]); XCTAssertEqual(g.totalBytes, 3_000_020_000)
    }

    func testFinderCopyTitle() {
        var c = FinderCopy(destination: "/Volumes/X")
        c.names = ["Photos"]; XCTAssertEqual(c.title, "Photos")
        c.names = ["Photos", "Videos"]; XCTAssertEqual(c.title, "“Photos” and “Videos”")
        c.names = ["Photos", "Videos", "Documents"]; XCTAssertEqual(c.title, "“Photos” and 2 more items")
    }

    func testCopiedFilesUpdatesSizes() {
        let f = CopiedFiles()
        f.add("/a", isDirectory: false, size: 0); f.add("/a", isDirectory: false, size: 5000); f.add("/d", isDirectory: true, size: 0)
        XCTAssertEqual(f.count, 1); XCTAssertEqual(f.histogram.totalBytes, 5000); XCTAssertEqual(f.histogram.totalCount, 1)
    }

    /// Finder reports in jumps. Between them, a few small files with little data look like a slow large file, which once
    /// gave 70 hours for the last 2.6 GB of a copy that had averaged 80 MB/s.
    func testRemainingTimeIgnoresTheGapsBetweenJumps() {
        var c = FinderCopy(destination: "/Users/test/Downloads")
        c.itemsTotal = 110_451; c.itemsDone = 89_666
        c.bytesTotal = 15_300_000_000; c.bytesDone = 12_700_000_000; c.elapsed = 158
        for i in 1...316 {
            let jump = i % 10 == 0
            c.samples.append(TransferSample(time: Double(i) / 2, rate: jump ? 800e6 : 10e3, filesPerSecond: jump ? 400 : 1))
        }
        let left = try? XCTUnwrap(c.remaining(nil))
        XCTAssertLessThan(left ?? .infinity, 120, "The copy has averaged 80 MB/s, so 2.6 GB cannot take hours")
        XCTAssertGreaterThan(c.timeFraction(nil), 0.5, "Most of the data and items are done")
    }

    /// A disk whose cache is full becomes much slower. The fast beginning must not make the rest look short.
    func testRemainingTimeFollowsADiskThatBecomesSlower() throws {
        var c = FinderCopy(destination: "/Volumes/X")
        c.itemsTotal = 10; c.itemsDone = 5; c.elapsed = 180
        c.bytesTotal = 60_000_000_000; c.bytesDone = 51_000_000_000
        for i in 1...360 { c.samples.append(TransferSample(time: Double(i) / 2, rate: i <= 120 ? 800e6 : 25e6, filesPerSecond: 0)) }
        XCTAssertEqual(try XCTUnwrap(c.remaining(nil)), 9e9 / 25e6, accuracy: 1)
    }

    /// Slow small files say nothing about the disk. Large files are judged on their own.
    func testFinderDiagnosisSeparatesPhases() {
        var c = FinderCopy(destination: "/Volumes/X")
        c.state = .finished; c.itemsTotal = 1502; c.itemsDone = 1502
        c.bytesTotal = 3_030_000_000; c.bytesDone = c.bytesTotal; c.elapsed = 20
        for i in 1...34 { c.samples.append(TransferSample(time: Double(i) / 2, rate: 1.76e6, filesPerSecond: 88)) }
        for i in 35...40 { c.samples.append(TransferSample(time: Double(i) / 2, rate: 1e9, filesPerSecond: 0)) }
        for _ in 0..<1500 { c.histogram.add(20_000) }; c.histogram.add(3_000_000_000)
        XCTAssertEqual(c.phases.smallSeconds, 17, accuracy: 0.01); XCTAssertEqual(c.phases.largeBytes, 3e9, accuracy: 1)
        let p = SpeedProfile(read: 1e9, write: 1e9, createOverhead: 0.002, openOverhead: 0, measured: true)
        let e = SpeedModel.estimate(c.histogram, from: p, to: p, sameDisk: false)
        let kinds = Diagnosis.finder(c, estimate: e, source: nil, target: nil).map(\.kind)
        XCTAssertTrue(kinds.contains(.speedNormal)); XCTAssertTrue(kinds.contains(.finderSlow));
        XCTAssertFalse(kinds.contains(.speedVeryLow))
    }

    func testOpenFilesListsOwnDescriptors() throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("diskeed-open-\(UUID().uuidString)")
        try Data([1]).write(to: u); defer { try? FileManager.default.removeItem(at: u) }
        let h = try FileHandle(forReadingFrom: u); defer { try? h.close() }
        XCTAssertTrue(Processes.openFiles(getpid()).contains { $0.hasSuffix(u.lastPathComponent) })
    }

    func testCopyRequestHandoff() throws {
        let name = "com.gicek.diskeed.test.\(UUID().uuidString)"
        defer { NSPasteboard(name: .init(name)).releaseGlobally() }
        let r = CopyRequest(sources: ["/a/résumé file", "/b"], destination: "/Volumes/X")
        let u = try XCTUnwrap(r.post(to: name))
        XCTAssertFalse(u.absoluteString.contains("Volumes"))
        XCTAssertNil(CopyRequest.take(URL(string: "diskeed://run?token=guess")!, from: name))
        XCTAssertEqual(CopyRequest.take(u, from: name), r)
        XCTAssertNil(CopyRequest.take(u, from: name), "A token works only once")
        let bad = try XCTUnwrap(CopyRequest(sources: ["relative"], destination: "/x").post(to: name))
        XCTAssertNil(CopyRequest.take(bad, from: name))
        // A request that was not taken in time is refused, and its paths leave the pasteboard.
        let late = try XCTUnwrap(r.post(to: name, date: Date().addingTimeInterval(-CopyRequest.lifetime - 1)))
        XCTAssertNil(CopyRequest.take(late, from: name))
        XCTAssertNil(NSPasteboard(name: .init(name)).pasteboardItems?.first)
        XCTAssertNil(CopyRequest.take(URL(string: "https://run?token=x")!, from: name), "Another scheme")
        let verify = CopyRequest(.verify, sources: ["/a/Photos"])
        XCTAssertEqual(CopyRequest.take(try XCTUnwrap(verify.post(to: name)), from: name), verify)
        XCTAssertNil(verify.checksumList)
        XCTAssertEqual(CopyRequest(.verify, sources: ["/a/Photos.SHA256"]).checksumList, "/a/Photos.SHA256")
        XCTAssertNil(CopyRequest(.verify, sources: ["/a/x.sha256", "/a/y"]).checksumList)
        XCTAssertNil(CopyRequest(.copy, sources: ["/a/x.sha256"]).checksumList)
    }
}
