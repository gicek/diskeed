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
        XCTAssertTrue(s.scan()); XCTAssertTrue(s.save())
        let d = try Data(contentsOf: url)
        for n in [0, 8, d.count / 2, d.count - 1] {
            try d.prefix(n).write(to: url)
            XCTAssertFalse(scanner().load())
        }
        try (d + Data([0])).write(to: url)
        XCTAssertFalse(scanner().load(), "Data after the end")
        var other = d
        other[0] ^= 1
        try other.write(to: url)
        XCTAssertFalse(scanner().load(), "Another format")
        try d.write(to: url)
        XCTAssertTrue(scanner().load())
    }

    /// Sizes that cannot be true must not be added up, which would end the app.
    func testSizesOfADamagedCacheAreRejected() throws {
        try write("src/sub/a", 10)
        let s = scanner(), url = s.cacheURL
        XCTAssertTrue(s.scan()); XCTAssertTrue(s.save())
        let d = try Data(contentsOf: url), root = s.root.utf8.count
        // The magic number, the root, the UUID of the events, the event, the time, the count, and the name and parent of the root.
        let size = 8 + 4 + root + 4 + 36 + 8 + 8 + 4 + 4 + root + 4
        for value in [Int64.max, -1] {
            var damaged = d
            withUnsafeBytes(of: value) { damaged.replaceSubrange(size..<size + 8, with: $0) }
            try damaged.write(to: url)
            XCTAssertFalse(scanner().load(), "\(value)")
        }
        try d.write(to: url)
        XCTAssertTrue(scanner().load())
    }

    /// A file with links in three folders is counted by one of them. Whichever loses its link, another one takes over.
    /// The folders are read again by hand, in every order: macOS does not always report the folder that changed.
    func testHardLinkInThreeFolders() throws {
        let folders = ["a", "b", "c"]
        for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
            try? fm.removeItem(atPath: tmp + "/src"); try? fm.removeItem(atPath: tmp + "/caches")
            try write("src/a/link", 3 << 20)
            for f in folders { try write("src/\(f)/other", 1000) }
            for f in folders.dropFirst() { link(tmp + "/src/a/link", tmp + "/src/\(f)/link") }
            let s = scanner()
            XCTAssertTrue(s.scan(threads: 1)); s.stopWatching()
            let all = folders.map { s.root + "/" + $0 }
            // Twice, so that the folders also wait in another order than the one in which they were read.
            s.reread(all.reversed()); s.reread(all)
            XCTAssertEqual(s.progress.allocated, du(tmp + "/src"))
            for (n, i) in order.enumerated() {
                try fm.removeItem(atPath: tmp + "/src/\(folders[i])/link")
                s.reread([all[i]])
                XCTAssertEqual(s.progress.allocated, du(tmp + "/src"), "\(order) after \(n + 1)")
            }
            XCTAssertLessThan(s.progress.allocated, 3 << 20)
        }
    }

    func testRereadShowsADeletionWithoutAnEvent() throws {
        try makeTree()
        let s = scanner()
        XCTAssertTrue(s.scan())
        s.stopWatching()
        try fm.removeItem(atPath: tmp + "/src/many")
        XCTAssertNotNil(s.summary(s.root + "/many"))
        s.reread([s.root])
        XCTAssertNil(s.summary(s.root + "/many"))
        XCTAssertEqual(s.progress.allocated, du(tmp + "/src"))
    }

    /// Waits until live updates have brought the index to the size on the disk.
    private func assertCatchesUp(_ s: SpaceScanner, _ folder: String = "", line: UInt = #line) {
        let want = du(tmp + "/src" + folder)
        waitUntil { s.summary(s.root + folder)?.allocated == want }
        XCTAssertEqual(s.summary(s.root + folder)?.allocated, want, line: line)
    }

    /// The size of a hard link counts in one folder. When the link there goes away, another folder takes over.
    func testHardLinkMovesToAnotherFolder() throws {
        try write("src/a/file", 3 << 20); try write("src/b/other", 1000); try write("src/c/other", 1000)
        link(tmp + "/src/a/file", tmp + "/src/b/link")
        let s = scanner()
        XCTAssertTrue(s.scan())
        XCTAssertEqual(s.progress.allocated, du(tmp + "/src"))
        // The folder that counts the file loses its link, whichever of the two it is.
        try fm.removeItem(atPath: tmp + "/src/a/file")
        assertCatchesUp(s)
        // A file with several links moves to a folder that had none.
        link(tmp + "/src/b/link", tmp + "/src/b/second")
        try fm.moveItem(atPath: tmp + "/src/b/link", toPath: tmp + "/src/c/link")
        try fm.moveItem(atPath: tmp + "/src/b/second", toPath: tmp + "/src/c/second")
        assertCatchesUp(s, "/b"); assertCatchesUp(s, "/c"); assertCatchesUp(s)

        // The saved index knows which folders wait for a link.
        link(tmp + "/src/c/link", tmp + "/src/a/back")
        waitUntil { s.summary(s.root + "/a")?.files == 1 }
        assertCatchesUp(s)
        XCTAssertTrue(s.save()); s.stopWatching()
        let t = scanner()
        XCTAssertTrue(t.load())
        try fm.removeItem(atPath: tmp + "/src/c")
        assertCatchesUp(t)
        XCTAssertGreaterThan(t.progress.allocated, 3 << 20)
    }

    /// Files in the root of another volume belong to that volume, like its folders.
    func testMountedVolumeIsLeftOut() throws {
        try write("src/own", 1 << 20)
        let image = tmp + "/t.dmg", mount = tmp + "/src/mount"
        try fm.createDirectory(atPath: mount, withIntermediateDirectories: true)
        try XCTSkipUnless(hdiutil("create", "-size", "40m", "-fs", "HFS+", "-volname", "T", image), "No disk image")
        try XCTSkipUnless(hdiutil("attach", image, "-nobrowse", "-mountpoint", mount), "The image could not be attached")
        defer { _ = hdiutil("detach", mount, "-force") }
        try write("src/mount/in the root", 8 << 20); try write("src/mount/folder/deeper", 8 << 20)
        let s = scanner()
        XCTAssertTrue(s.scan())
        XCTAssertEqual(s.progress.allocated, du(tmp + "/src")); XCTAssertEqual(s.progress.files, 1)
        let info = FolderInfo(paths: [tmp + "/src"])
        info.run()
        XCTAssertEqual(info.summary.allocated, du(tmp + "/src")); XCTAssertEqual(info.summary.files, 1)
    }

    func testSavesOnlyWhatIsUpToDate() throws {
        try write("src/a", 10)
        let s = scanner()
        XCTAssertFalse(s.save(), "Nothing is scanned yet")
        XCTAssertTrue(s.scan()); XCTAssertTrue(s.save())
        // Several threads may save at once.
        DispatchQueue.concurrentPerform(iterations: 8) { _ in XCTAssertTrue(s.save()) }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tmp + "/caches").count, 1)
        let t = scanner()
        XCTAssertTrue(t.load())
        // Earlier events may still be arriving. Once they are in the index, it can be saved again.
        waitUntil { t.save() }
        XCTAssertTrue(t.save())
    }

    func testOnChangeCanBeSetWhileWatching() throws {
        try write("src/a", 10)
        let s = scanner(), changed = Locked(false)
        XCTAssertTrue(s.scan())
        s.onChange = { changed.withLock { $0 = true } }
        try write("src/b", 10)
        waitUntil { changed.current }
        XCTAssertTrue(changed.current)
        XCTAssertEqual(s.contents(s.root).map(\.name).sorted(), ["a", "b"])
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
