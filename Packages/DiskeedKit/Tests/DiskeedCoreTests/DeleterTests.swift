import XCTest
@testable import DiskeedCore

final class DeleterTests: DiskTestCase {
    func testDeletesAFolderButNotWhatItsLinksPointTo() throws {
        try makeTree()
        try write("outside/kept.txt", 100)
        try fm.createSymbolicLink(atPath: tmp + "/src/to file", withDestinationPath: tmp + "/outside/kept.txt")
        try fm.createSymbolicLink(atPath: tmp + "/src/to folder", withDestinationPath: tmp + "/outside")

        let d = Deleter(paths: [tmp + "/src"])
        d.prepare()
        XCTAssertEqual(d.status.phase, .ready)
        XCTAssertGreaterThan(d.status.itemsTotal, 300); XCTAssertGreaterThan(d.status.bytesTotal, 5 << 20)
        let s = d.run()
        XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.failures, [])
        XCTAssertEqual(s.itemsDone, s.itemsTotal); XCTAssertEqual(s.bytesDone, s.bytesTotal)
        XCTAssertFalse(fm.fileExists(atPath: tmp + "/src"))
        XCTAssertTrue(fm.fileExists(atPath: tmp + "/outside/kept.txt"), "Links are removed, never followed")
    }

    func testDeletesASingleFileAndIgnoresMissingItems() throws {
        try write("src/one.bin", 5000)
        let d = Deleter(paths: [tmp + "/src/one.bin", tmp + "/src/missing"])
        d.prepare()
        XCTAssertEqual(d.status.itemsTotal, 1)
        XCTAssertEqual(d.run().failures, []); XCTAssertFalse(fm.fileExists(atPath: tmp + "/src/one.bin"))
    }

    func testReportsALockedFileOnce() throws {
        try write("src/a/b/locked.txt", 10); try write("src/a/free.txt", 10)
        let locked = tmp + "/src/a/b/locked.txt"
        XCTAssertEqual(chflags(locked, UInt32(UF_IMMUTABLE)), 0)
        defer { chflags(locked, 0) }
        let d = Deleter(paths: [tmp + "/src"])
        d.prepare()
        let s = d.run()
        XCTAssertEqual(s.phase, .finished)
        XCTAssertEqual(s.failureCount, 1, "The folders above it are not reported as well")
        XCTAssertTrue(s.failures[0].contains("locked.txt"))
        XCTAssertTrue(fm.fileExists(atPath: locked), "A locked item is not unlocked")
        XCTAssertFalse(fm.fileExists(atPath: tmp + "/src/a/free.txt"))
    }

    func testCancelBeforeTheStartDeletesNothing() throws {
        try makeTree()
        let d = Deleter(paths: [tmp + "/src"])
        d.prepare(); d.cancel()
        XCTAssertEqual(d.run().phase, .cancelled)
        XCTAssertTrue(fm.fileExists(atPath: tmp + "/src/sizes/exactly 1M"))
    }

    func testRefusesVolumesAndTheFoldersOfMacOS() {
        let home = "/Users/test", mounted: (String) -> Bool = { $0 == "/Volumes/Disk" }
        func refused(_ p: String) -> Bool { Deleter.refusal(p, home: home, isMountPoint: mounted) != nil }
        for p in ["/", "/Users", "/Applications", "/System/Library/Fonts", "/usr/local/bin", "/Volumes", "/Volumes/Disk", "/Volumes/Disk/"]
        {
            XCTAssertTrue(refused(p), p)
        }
        for p in [home, home + "/", home + "/Documents", home + "/Library", "relative/path"] { XCTAssertTrue(refused(p), p) }
        for p in ["/Volumes/Disk/CrymoDrive", home + "/Downloads/old", home + "/Developer/x/target", "/Applications/Old.app"] {
            XCTAssertFalse(refused(p), p)
        }
    }

    func testOverlapsWithACopy() {
        XCTAssertTrue(Deleter.overlaps("/Volumes/Disk/a", ["/Volumes/Disk/a/b"]), "It contains a source")
        XCTAssertTrue(Deleter.overlaps("/Volumes/Disk/a/b", ["/Volumes/Disk/a"]), "It is inside a source")
        XCTAssertTrue(Deleter.overlaps("/Volumes/Disk/a/", ["/Volumes/Disk/a"]))
        XCTAssertFalse(Deleter.overlaps("/Volumes/Disk/ab", ["/Volumes/Disk/a"]), "Only whole names count")
    }

    func testReplacementAfterConfirmationIsKept() throws {
        try write("src/a", 10)
        let path = tmp + "/src/a"
        let selection = try Deleter.Identity(path: path)
        try selection.check(path)
        let d = Deleter(paths: [path])
        d.prepare()
        try fm.moveItem(atPath: path, toPath: tmp + "/old")
        try write("src/a", 10)
        XCTAssertEqual(d.run().failureCount, 1)
        XCTAssertThrowsError(try selection.check(path))
        XCTAssertTrue(fm.fileExists(atPath: path))
    }

    func testReplacedParentDoesNotRedirectDeletion() throws {
        try write("src/a", 10)
        let d = Deleter(paths: [tmp + "/src/a"])
        d.prepare()
        try fm.moveItem(atPath: tmp + "/src", toPath: tmp + "/old")
        try fm.createSymbolicLink(atPath: tmp + "/src", withDestinationPath: tmp + "/old")
        XCTAssertEqual(d.run().failureCount, 1)
        XCTAssertTrue(fm.fileExists(atPath: tmp + "/old/a"))
    }

    func testAliasesAndCaseOnTheActualVolume() throws {
        try write("src/a", 10)
        let src = tmp + "/src"
        try fm.createSymbolicLink(atPath: tmp + "/other", withDestinationPath: src)
        XCTAssertTrue(Deleter.overlaps(src, [tmp + "/other/a"]))
        XCTAssertTrue(Deleter.overlaps(src, ["/"]))
        if volumeIsCaseSensitive(tmp) == false {
            XCTAssertTrue(Deleter.overlaps(src, [tmp + "/SRC/a"]))
        }
        try fm.createDirectory(atPath: src + "/Documents", withIntermediateDirectories: true)
        XCTAssertNotNil(Deleter.refusal(tmp + "/other/Documents", home: src))
    }

    func testPreflightAndReservationsAgreeForAliases() throws {
        let src = tmp + "/src", alias = tmp + "/alias"
        try fm.createSymbolicLink(atPath: alias, withDestinationPath: src)
        try write("src/a", 8)
        let access = try PathAccess.acquire([src])
        defer { access.release() }
        for path in [alias, alias + "/a", alias + "/pending", tmp] {
            XCTAssertTrue(Deleter.overlaps(path, [src]))
            XCTAssertThrowsError(try PathAccess.acquire([path], deleting: true))
        }
        XCTAssertFalse(Deleter.overlaps(tmp + "/src2", [src]))
    }

    func testDeletionAndReadersExcludeEachOtherInBothOrders() throws {
        try write("src/a", 10)
        let src = tmp + "/src", item = src + "/a"
        let reader = try PathAccess.acquire([item])
        let d = Deleter(paths: [src])
        d.prepare()
        XCTAssertEqual(d.run().failureCount, 1)
        XCTAssertTrue(fm.fileExists(atPath: item))
        reader.release()
        let deletion = try PathAccess.acquire([src], deleting: true)
        XCTAssertThrowsError(try PathAccess.acquire([item]))
        XCTAssertThrowsError(try PathAccess.acquire([src], deleting: true))
        XCTAssertEqual(CopyEngine(plan: plan()).run().phase, .failed)
        XCTAssertEqual(Verifier(.digest([item])).run().phase, .failed)
        let separate = try PathAccess.acquire([tmp + "/dst"])
        separate.release()
        deletion.release()
        XCTAssertEqual(Verifier(.digest([item])).run().phase, .finished)
    }
}
