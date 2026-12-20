import XCTest
@testable import DiskeedCore

final class CopyEngineTests: DiskTestCase {
    func testCopyPreservesEverything() throws {
        try makeTree()
        let s = CopyEngine(plan: plan(), verify: true).run()
        XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.failures, [])
        XCTAssertEqual(s.cloned, 0); XCTAssertEqual(s.verified, 305)
        XCTAssertEqual(s.bytesDone, s.bytesTotal); XCTAssertEqual(s.filesDone, s.filesTotal)
        try assertIdentical(); assertNoParts()
        let f = tmp + "/dst/src/données/small file.txt"
        var st = stat(); stat(f, &st)
        XCTAssertEqual(st.st_mode & 0o777, 0o640)
        var buf = [UInt8](repeating: 0, count: 8)
        XCTAssertEqual(getxattr(f, "com.test.tag", &buf, 8, 0, 0), 5)
        for p in ["/dst/src/sizes/large.bin", "/dst/src/many"] {
            stat(tmp + p, &st); XCTAssertEqual(st.st_mtimespec.tv_sec, 1_600_000_000, p)
        }
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: tmp + "/dst/src/broken"), "missing")
    }

    func testCountsFolders() throws {
        try makeTree()
        let p = plan()
        let s = CopyEngine(plan: p).run()
        XCTAssertGreaterThan(p.directories.count, 1)
        XCTAssertEqual(s.foldersTotal, p.directories.count); XCTAssertEqual(s.foldersDone, s.foldersTotal)
        XCTAssertEqual(s.foldersToFinish, p.directories.count, "Every folder is new"); XCTAssertEqual(s.foldersFinished, s.foldersToFinish)
        XCTAssertNil(s.wait, "A finished copy waits for nothing")

        let again = CopyEngine(plan: plan()).run()
        XCTAssertEqual(again.foldersDone, p.directories.count)
        XCTAssertEqual(again.foldersToFinish, 0, "Existing folders stay as they are")
    }

    func testSaysWhatTheCopyWaitsFor() {
        var s = TransferStatus()
        s.phase = .preparing
        XCTAssertEqual(s.wait, .checkingDestination, "The engine has not started")
        let e = TransferEstimate(
            bandwidth: 1e8, perFile: 0.001, bucketSeconds: [60, 0, 0, 0, 0], totalBytes: 6_000_000_000, measured: true)
        XCTAssertEqual(s.fraction(e), 0, "Without totals, nothing is left, which is not almost done")
        s.foldersTotal = 40; s.foldersDone = 12
        XCTAssertEqual(s.wait, .creatingFolders(done: 12, total: 40))

        s.phase = .copying; s.currentFile = "a/b.mov"; s.lastProgress = 10; s.elapsed = 14
        XCTAssertNil(s.wait, "Short gaps are normal")
        s.elapsed = 10 + TransferStatus.stallSeconds
        XCTAssertEqual(s.wait, .stalled(seconds: TransferStatus.stallSeconds))
        s.isDownloading = true
        XCTAssertEqual(s.wait, .downloading(name: "b.mov"), "iCloud says more than the time")
        s.foldersToFinish = 40; s.foldersFinished = 3
        XCTAssertEqual(s.wait, .finishingFolders(done: 3, total: 40), "No data moves after the last file")
        s.paused = true
        XCTAssertNil(s.wait, "A paused copy waits for the user")
        s.paused = false; s.phase = .flushing
        XCTAssertNil(s.wait, "The phase says it already")
    }

    func testCloneOnSameVolume() throws {
        try makeTree()
        let p = plan(true); try XCTSkipUnless(p.canClone)
        let s = CopyEngine(plan: p).run()
        XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.written, 0); XCTAssertEqual(s.cloned, 305)
        XCTAssertTrue(s.isCloneOnly); XCTAssertFalse(TransferStatus().isCloneOnly, "Nothing was copied yet")
        try assertIdentical()
    }

    func testVerifiedCloneReadsBothFilesAndExportsDigest() throws {
        try write("src/photo", 4096)
        let p = plan(true)
        try XCTSkipUnless(p.canClone)
        let engine = CopyEngine(plan: p, verify: true)
        let result = engine.run()
        XCTAssertEqual(result.cloned, 1)
        XCTAssertEqual(result.verified, 1)
        XCTAssertEqual(result.verificationTotal, 4096)
        XCTAssertEqual(result.verifyBytes, 4096)
        XCTAssertEqual(engine.checksums.entries.map(\.path), ["src/photo"])
        XCTAssertEqual(result.written, 0)
    }

    func testRerunSkipsAndChangedFileKeepsBoth() throws {
        try makeTree()
        CopyEngine(plan: plan()).run()
        let again = CopyEngine(plan: plan()).run()
        XCTAssertEqual(again.skipped, again.filesTotal); XCTAssertEqual(again.written, 0)

        let old = try Data(contentsOf: URL(fileURLWithPath: tmp + "/dst/src/données/small file.txt"))
        try write("src/données/small file.txt", 999)
        CopyEngine(plan: plan()).run()
        XCTAssertEqual(
            try Data(contentsOf: URL(fileURLWithPath: tmp + "/dst/src/données/small file.txt")), old,
            "The default policy must not overwrite")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: tmp + "/dst/src/données/small file 2.txt")).count, 999)
        // What was kept under a numbered name is found again, so a repeated copy does not add a third file.
        XCTAssertEqual(CopyEngine(plan: plan()).run().skipped, again.filesTotal)
        XCTAssertFalse(fm.fileExists(atPath: tmp + "/dst/src/données/small file 3.txt"))
    }

    func testOverwriteAndSkip() throws {
        try write("src/a.txt", 100); try write("dst/src/a.txt", 5)
        XCTAssertEqual(CopyEngine(plan: plan(), policy: .skip).run().skipped, 1)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: tmp + "/dst/src/a.txt")).count, 5)
        CopyEngine(plan: plan(), policy: .overwrite).run()
        try assertIdentical()
    }

    func testCancelLeavesNoPartialFile() throws {
        try write("src/big.bin", 600 << 20)
        let e = CopyEngine(plan: plan())
        DispatchQueue.global().async {
            waitUntil { e.status.written > 0 }
            e.cancel()
        }
        XCTAssertEqual(e.run().phase, .cancelled)
        XCTAssertFalse(fm.fileExists(atPath: tmp + "/dst/src/big.bin")); assertNoParts()
    }

    func testCancelDuringVerificationKeepsTheCopy() throws {
        try write("src/big.bin", 400 << 20)
        let e = CopyEngine(plan: plan(), verify: true)
        DispatchQueue.global().async {
            waitUntil { e.status.phase == .verifying }
            e.cancel()
        }
        let s = e.run()
        XCTAssertEqual(s.phase, .cancelled); XCTAssertEqual(s.failures, [], "A verification that did not end found nothing")
        XCTAssertTrue(fm.contentsEqual(atPath: tmp + "/src/big.bin", andPath: tmp + "/dst/src/big.bin"), "The copy is complete")
        assertNoParts()
    }

    func testPauseStopsProgress() throws {
        try write("src/big.bin", 800 << 20)
        let e = CopyEngine(plan: plan()), done = expectation(description: "done")
        DispatchQueue.global().async {
            e.run(); done.fulfill()
        }
        waitUntil { e.status.written > 0 }
        e.setPaused(true)
        // Blocks that were already being written may still finish.
        var written: Int64 = -1
        waitUntil {
            defer { written = e.status.written; usleep(200_000) }
            return written == e.status.written
        }
        usleep(300_000)
        XCTAssertEqual(e.status.written, written)
        XCTAssertLessThan(written, 800 << 20)
        e.setPaused(false); wait(for: [done], timeout: 60)
        XCTAssertEqual(e.status.phase, .finished); XCTAssertLessThan(e.status.elapsed, 60)
        try assertIdentical()
    }

    func testDifferentSymlinkKeepsBoth() throws {
        try fm.createSymbolicLink(atPath: tmp + "/src/same", withDestinationPath: "a")
        try fm.createSymbolicLink(atPath: tmp + "/src/other", withDestinationPath: "new")
        try fm.createDirectory(atPath: tmp + "/dst/src", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: tmp + "/dst/src/same", withDestinationPath: "a")
        try fm.createSymbolicLink(atPath: tmp + "/dst/src/other", withDestinationPath: "old")
        let s = CopyEngine(plan: plan()).run()
        XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.skipped, 1)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: tmp + "/dst/src/other"), "old")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: tmp + "/dst/src/other 2"), "new")
    }

    func testNeverWritesThroughSymlinkedFolder() throws {
        try write("src/a.bin", 5000)
        try fm.createSymbolicLink(atPath: tmp + "/dst/src", withDestinationPath: tmp + "/src")
        let before = try fm.attributesOfItem(atPath: tmp + "/src/a.bin")[.systemFileNumber] as? Int
        XCTAssertEqual(CopyEngine(plan: plan(), policy: .overwrite).run().phase, .failed)
        XCTAssertEqual(try fm.attributesOfItem(atPath: tmp + "/src/a.bin")[.systemFileNumber] as? Int, before)
    }

    func testRetryRestoresFolderMetadata() throws {
        try write("src/sub/a.bin", 5000)
        chmod(tmp + "/src/sub", 0o755)
        var t = [timeval(tv_sec: 1_600_000_000, tv_usec: 0), timeval(tv_sec: 1_600_000_000, tv_usec: 0)]
        utimes(tmp + "/src/sub", &t)
        // As after an interruption: the folders exist, but their permissions are not restored yet.
        for d in ["/dst/src", "/dst/src/sub"] { mkdir(tmp + d, 0o700) }
        let e = CopyEngine(plan: plan(), resuming: ["src", "src/sub"])
        XCTAssertEqual(e.run().phase, .finished)
        XCTAssertEqual(e.createdDirectories, ["src", "src/sub"])
        let a = try fm.attributesOfItem(atPath: tmp + "/dst/src/sub")
        XCTAssertEqual(a[.posixPermissions] as? Int, 0o755)
        XCTAssertEqual((a[.modificationDate] as? Date)?.timeIntervalSince1970, 1_600_000_000)
    }

    func testUnreadableFileIsReportedNotFatal() throws {
        try write("src/ok", 10); try write("src/secret", 10); chmod(tmp + "/src/secret", 0)
        let s = CopyEngine(plan: plan()).run()
        XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.failures.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: tmp + "/dst/src/ok")); assertNoParts()
    }

    func testLeavesOutSystemFiles() throws {
        try write("src/.DS_Store", 10); try write("src/sub/.DS_Store", 10); try write("src/sub/.localized", 0)
        try write("src/.Spotlight-V100/Store-V2/index", 10); try write("src/sub/.DS_Store.txt", 10); try write("src/.hidden", 10)
        try write("src/sub/a", 10)
        func plan(_ handling: SystemFiles.Handling, source: String = "/src") -> CopyPlan {
            CopyPlanner.plan(sources: [tmp + source], destination: tmp + "/dst", volumes: [], systemFiles: handling)
        }
        let kept = plan(.keep)
        XCTAssertEqual(kept.files.count, 7); XCTAssertEqual(kept.systemFilesLeftOut, 0)
        let p = plan(.leaveOut)
        XCTAssertEqual(Set(p.files.map(\.relative)), ["src/sub/.DS_Store.txt", "src/.hidden", "src/sub/a"])
        XCTAssertEqual(Set(p.directories.map(\.relative)), ["src", "src/sub"])
        XCTAssertEqual(p.systemFilesLeftOut, 4, "a folder counts once")
        XCTAssertEqual(p.totalBytes, 30)
        // Chosen by itself, such a file is copied.
        XCTAssertEqual(plan(.leaveOut, source: "/src/.DS_Store").files.map(\.relative), [".DS_Store"])
        XCTAssertEqual(CopyEngine(plan: p).run().phase, .finished)
        XCTAssertEqual(Set(try fm.subpathsOfDirectory(atPath: tmp + "/dst/src")), ["sub", "sub/.DS_Store.txt", ".hidden", "sub/a"])
        // Without a known destination, as here, nothing is left out by default.
        XCTAssertEqual(plan(.automatic).systemFilesLeftOut, 0)
    }

    func testSystemFilesStayOnBuiltInDisks() {
        func volume(_ kind: VolumeInfo.Kind) -> VolumeInfo {
            VolumeInfo(
                path: "/Volumes/X", name: "X", kind: kind, fileSystem: "exfat", total: 1000, available: 500, blockSize: 4096,
                readOnly: false, bsdName: nil, wholeDisk: nil, model: nil, protocolName: "", link: nil, portKey: nil, usb: nil,
                viaHub: false, uuid: nil)
        }
        for kind in [VolumeInfo.Kind.external, .network, .diskImage] {
            XCTAssertTrue(SystemFiles.leavesOut(.automatic, destination: volume(kind)))
            XCTAssertFalse(SystemFiles.leavesOut(.keep, destination: volume(kind)))
        }
        XCTAssertFalse(SystemFiles.leavesOut(.automatic, destination: volume(.internalDisk)))
        XCTAssertTrue(SystemFiles.leavesOut(.leaveOut, destination: volume(.internalDisk)))
        XCTAssertFalse(SystemFiles.leavesOut(.automatic, destination: nil))
        XCTAssertTrue(SystemFiles.contains(".DS_Store")); XCTAssertFalse(SystemFiles.contains(".ds_store"))
        XCTAssertFalse(SystemFiles.contains("DS_Store")); XCTAssertFalse(SystemFiles.contains(".gitignore"))
    }

    func testPlannerNamesTheProblem() throws {
        try write("src/a/b", 1); try write("file", 1)
        func problems(_ source: String, _ destination: String) -> [String] {
            CopyPlanner.plan(sources: [tmp + source], destination: tmp + destination, volumes: []).problems
        }
        XCTAssertEqual(problems("/src", "/src/a"), ["The destination is inside “src”."])
        XCTAssertEqual(problems("/src", ""), ["“src” is already in the destination folder."])
        XCTAssertEqual(problems("/src", "/missing"), ["The destination folder was not found."])
        XCTAssertEqual(problems("/nope", "/dst"), ["“\(tmp)/nope” was not found."])
        XCTAssertEqual(problems("/src", "/file"), ["The destination is not a folder."])
        // The same folders through a symbolic link, which a comparison of paths would miss.
        try fm.createSymbolicLink(atPath: tmp + "/link", withDestinationPath: tmp + "/src")
        XCTAssertEqual(problems("/link/a", "/src"), ["“a” is already in the destination folder."])
        XCTAssertEqual(problems("/src", "/link/a"), ["The destination is inside “src”."])
        XCTAssertTrue(FileIdentity.contains(tmp + "/src", tmp + "/link/a/b"))
        XCTAssertFalse(FileIdentity.contains(tmp + "/src/a", tmp + "/dst"))
    }

    /// A file where the copy needs a folder stays, and only the content of that folder is left out.
    func testFolderNameTakenByFile() throws {
        try write("src/sub/a", 10); try write("src/sub/deeper/b", 10); try write("src/ok", 10); try write("dst/src/sub", 5)
        let p = plan()
        XCTAssertEqual(p.problems, ["The destination has an item named “src/sub” that is not a folder."])
        for policy in ConflictPolicy.allCases {
            let s = CopyEngine(plan: p, policy: policy).run()
            XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.failures.count, 1); XCTAssertEqual(s.filesDone, s.filesTotal)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: tmp + "/dst/src/sub")).count, 5)
            XCTAssertTrue(fm.fileExists(atPath: tmp + "/dst/src/ok"))
        }
    }

    /// Leaves the beginning of a large file under the name that an interrupted copy would have used.
    private func leavePart(of rel: String, bytes: Int, damageAt: Int? = nil) throws -> String {
        let p = plan()
        let item = try XCTUnwrap(p.files.first { $0.relative == rel })
        var data = try Data(contentsOf: URL(fileURLWithPath: tmp + "/" + rel)).prefix(bytes)
        if let damageAt { data[damageAt] ^= 1 }
        let folder = tmp + "/dst/" + (rel as NSString).deletingLastPathComponent
        try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let part = folder + "/" + CopyEngine.partName(item, network: false)
        let fd = try XCTUnwrap(CopyEngine.openPart(part))
        defer { close(fd) }
        try data.withUnsafeBytes { try writeFully(fd, $0.baseAddress!, bytes) }
        return part
    }

    func testResumePoint() {
        let block: Int64 = 16 << 20
        XCTAssertEqual(CopyEngine.resumePoint(part: 0, size: 100 * block), 0)
        XCTAssertEqual(CopyEngine.resumePoint(part: 2 * block - 1, size: 100 * block), 0, "Too little to be worth it")
        XCTAssertEqual(CopyEngine.resumePoint(part: 2 * block, size: 100 * block), block, "The last block may be incomplete")
        XCTAssertEqual(CopyEngine.resumePoint(part: 5 * block + 7, size: 100 * block), 4 * block)
        XCTAssertEqual(CopyEngine.resumePoint(part: 101 * block, size: 100 * block), 0, "Larger than the file")
    }

    func testContinuesAnInterruptedLargeFile() throws {
        let size = (80 << 20) + 5, block = 16 << 20
        try write("src/big.bin", size)
        let part = try leavePart(of: "src/big.bin", bytes: 3 * block + 1000)
        // Older than an hour, like a part that the cleanup would remove.
        var old = [timeval(tv_sec: time(nil) - 7200, tv_usec: 0), timeval(tv_sec: time(nil) - 7200, tv_usec: 0)]
        utimes(part, &old)
        let s = CopyEngine(plan: plan(), verify: true).run()
        XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.failures, [])
        XCTAssertEqual(s.resumed, Int64(2 * block), "Whole blocks without the last one")
        XCTAssertEqual(s.written, Int64(size - 2 * block)); XCTAssertEqual(s.bytesDone, Int64(size)); XCTAssertEqual(s.verified, 1)
        try assertIdentical(); assertNoParts()
        let profile = SpeedProfile(read: 1e9, write: 1e9, createOverhead: 0, openOverhead: 0, measured: true)
        let estimate = SpeedModel.estimate(plan().histogram, from: profile, to: profile, sameDisk: false)
        XCTAssertTrue(Diagnosis.transfer(.init(plan: plan(), estimate: estimate, status: s)).contains { $0.kind == .resumed })
    }

    func testStartsOverWhenThePartDoesNotMatch() throws {
        let size = 80 << 20, block = 16 << 20
        try write("src/big.bin", size)
        _ = try leavePart(of: "src/big.bin", bytes: 3 * block, damageAt: 2 * block - 5)
        let s = CopyEngine(plan: plan()).run()
        XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.resumed, 0); XCTAssertEqual(s.written, Int64(size))
        try assertIdentical(); assertNoParts()
    }

    func testResumeChecksEveryRetainedBlock() throws {
        let block = 16 << 20
        try write("src/big.bin", 5 * block)
        for offset in [5, block + 5, 2 * block + 5] {
            _ = try leavePart(of: "src/big.bin", bytes: 4 * block, damageAt: offset)
            let result = CopyEngine(plan: plan(), verify: offset > 2 * block).run()
            XCTAssertEqual(result.phase, .finished)
            XCTAssertEqual(result.failures, [])
            XCTAssertEqual(result.resumed, 0)
            try assertIdentical()
            try fm.removeItem(atPath: tmp + "/dst/src/big.bin")
        }
    }

    func testPartsFromDifferentSourceRootsDoNotCollide() {
        let a = CopyItem(base: tmp + "/one", relative: "test", kind: .file, size: 80 << 20, modified: 100)
        let b = CopyItem(base: tmp + "/two", relative: "test", kind: .file, size: a.size, modified: a.modified)
        XCTAssertNotEqual(CopyEngine.partName(a, network: false), CopyEngine.partName(b, network: false))
    }

    func testPartMustBeMarkedAndHaveNoOtherLinks() throws {
        let path = tmp + "/dst/" + CopyEngine.temporaryName(network: false)
        close(try XCTUnwrap(CopyEngine.openPart(path)))
        try fm.linkItem(atPath: path, toPath: tmp + "/src/safe")
        XCTAssertNil(CopyEngine.openPart(path))
        try write("dst/unmarked", 32)
        XCTAssertNil(CopyEngine.openPart(tmp + "/dst/unmarked"))
        try fm.createSymbolicLink(atPath: tmp + "/dst/link", withDestinationPath: tmp + "/src/safe")
        XCTAssertNil(CopyEngine.openPart(tmp + "/dst/link"))
    }

    func testCleanupSkipsLockedAndUnmarkedFiles() throws {
        try write("src/a", 8)
        let path = tmp + "/dst/" + CopyEngine.temporaryName(network: false)
        let fd = try XCTUnwrap(CopyEngine.openPart(path))
        defer { close(fd) }
        let other = "dst/" + CopyEngine.temporaryName(network: false)
        try write(other, 8)
        for name in [path, tmp + "/" + other] {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: name)
        }
        XCTAssertEqual(CopyEngine(plan: plan()).run().failures, [])
        XCTAssertTrue(fm.fileExists(atPath: path))
        XCTAssertTrue(fm.fileExists(atPath: tmp + "/" + other))
    }

    func testConcurrentCommitsHaveOneWinner() throws {
        for mode in 0...2 {
            let dir = tmp + "/dst/commit-\(mode)"
            let parts = (0..<8).map { dir + "/part-\($0)" }
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            for (index, path) in parts.enumerated() {
                try Data([UInt8(index)]).write(to: URL(fileURLWithPath: path))
            }
            let final = dir + "/winner", winners = Locked<[Int]>([])
            DispatchQueue.concurrentPerform(iterations: parts.count) { i in
                do {
                    if mode == 2 {
                        try CopyEngine.reserveAndPublish(parts[i], to: final)
                    } else {
                        try CopyEngine.publish(parts[i], to: final, tryRename: mode == 0)
                    }
                    winners.withLock { $0.append(i) }
                } catch {}
            }
            XCTAssertEqual(winners.current.count, 1)
            let winner = try XCTUnwrap(winners.current.first)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: final)), Data([UInt8(winner)]))
            for (i, path) in parts.enumerated() { XCTAssertEqual(fm.fileExists(atPath: path), i != winner) }
        }
    }

    func testExclusivePublicationPreservesCompetingFile() throws {
        try write("dst/part", 17)
        try write("dst/final", 23)
        let part = tmp + "/dst/part", final = tmp + "/dst/final"
        let original = try Data(contentsOf: URL(fileURLWithPath: final))
        let method = Locked(CopyEngine.Publication.exclusive)
        for rename in [true, false] {
            XCTAssertThrowsError(try CopyEngine.publish(part, to: final, tryRename: rename, learned: method))
            XCTAssertEqual(method.current, .exclusive)
        }
        XCTAssertThrowsError(try CopyEngine.reserveAndPublish(part, to: final))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: final)), original)
        try CopyEngine.publish(part, to: tmp + "/dst/free", tryRename: false, learned: method)
        XCTAssertEqual(method.current, .hardLink)
        XCTAssertFalse(fm.fileExists(atPath: part))
        XCTAssertTrue(fm.fileExists(atPath: tmp + "/dst/free"))
    }

    func testChangedSourceDoesNotContinue() throws {
        try write("src/big.bin", 80 << 20)
        let part = try leavePart(of: "src/big.bin", bytes: 48 << 20)
        try write("src/big.bin", 80 << 20)
        var t = [timeval(tv_sec: 1_700_000_000, tv_usec: 0), timeval(tv_sec: 1_700_000_000, tv_usec: 0)]
        utimes(tmp + "/src/big.bin", &t)
        let s = CopyEngine(plan: plan()).run()
        XCTAssertEqual(s.resumed, 0, "Another modification time gives another name")
        XCTAssertTrue(fm.contentsEqual(atPath: tmp + "/src/big.bin", andPath: tmp + "/dst/src/big.bin"))
        XCTAssertTrue(fm.fileExists(atPath: part), "Too young to be removed. The cleanup of a later copy removes it")
    }

    func testSkippedFileLeavesNoPart() throws {
        try write("src/big.bin", 70 << 20)
        XCTAssertEqual(CopyEngine(plan: plan()).run().phase, .finished)
        _ = try leavePart(of: "src/big.bin", bytes: 40 << 20)
        let s = CopyEngine(plan: plan()).run()
        XCTAssertEqual(s.skipped, 1); assertNoParts()
    }

    func testSecondCopyOfTheSameFileGetsItsOwnPart() throws {
        try write("src/big.bin", 70 << 20)
        let item = try XCTUnwrap(plan().files.first)
        let path = tmp + "/dst/" + CopyEngine.partName(item, network: false)
        let first = try XCTUnwrap(CopyEngine.openPart(path))
        XCTAssertNil(CopyEngine.openPart(path), "Another copy is writing it")
        XCTAssertEqual(CopyEngine(plan: plan()).run().phase, .finished)
        close(first)
        XCTAssertTrue(CopyEngine.isPart((path as NSString).lastPathComponent))
    }

    func testRemovesOldTemporaryFiles() throws {
        try write("src/sub/a", 10)
        let old = "/dst/" + CopyEngine.temporaryName(network: false), nested = "/dst/src/sub/" + CopyEngine.temporaryName(network: true)
        let recent = "/dst/" + CopyEngine.temporaryName(network: false), users = "/dst/notes" + CopyEngine.partSuffix
        for f in [old, nested, recent, users] { try write(String(f.dropFirst()), 10) }
        for file in [old, nested] {
            try fm.removeItem(atPath: tmp + file)
            close(try XCTUnwrap(CopyEngine.openPart(tmp + file)))
        }
        let past = Date().addingTimeInterval(-2 * CopyEngine.stalePartAge)
        for f in [old, nested, users] { try fm.setAttributes([.modificationDate: past], ofItemAtPath: tmp + f) }
        XCTAssertEqual(CopyEngine(plan: plan()).run().phase, .finished)
        XCTAssertFalse(fm.fileExists(atPath: tmp + old)); XCTAssertFalse(fm.fileExists(atPath: tmp + nested))
        XCTAssertTrue(fm.fileExists(atPath: tmp + recent), "Another copy may still write to it")
        XCTAssertTrue(fm.fileExists(atPath: tmp + users), "Not a name of the engine")
    }

    func testNumberedName() {
        XCTAssertEqual(CopyEngine.numberedName("/dst/a.txt", 2), "/dst/a 2.txt")
        XCTAssertEqual(CopyEngine.numberedName("/dst/folder", 3), "/dst/folder 3")
        XCTAssertEqual(CopyEngine.nameKey("/dst/A.txt", ignoresCase: true), CopyEngine.nameKey("/dst/a.TXT", ignoresCase: true))
        XCTAssertNotEqual(CopyEngine.nameKey("/dst/A.txt", ignoresCase: false), CopyEngine.nameKey("/dst/a.txt", ignoresCase: false))
        XCTAssertEqual(CopyEngine.nameKey("/dst/\u{E9}", ignoresCase: false), CopyEngine.nameKey("/dst/e\u{301}", ignoresCase: false))
    }

    /// A source that tells names apart by case can hold both. On a destination that does not, neither may replace the other.
    func testNamesThatDifferInCaseKeepBoth() throws {
        try XCTSkipUnless(volumeIsCaseSensitive(tmp) == false)
        try write("src/a.txt", 100)
        for policy in ConflictPolicy.allCases {
            try? fm.removeItem(atPath: tmp + "/dst/src")
            var p = plan()
            let a = try XCTUnwrap(p.files.first)
            // The volume of the test ignores case, so both names read the same file.
            p.files = (0..<20).map {
                CopyItem(base: a.base, relative: $0 % 2 == 0 ? "src/a.txt" : "src/A.txt", kind: .file, size: a.size, modified: a.modified)
            }
            let s = CopyEngine(plan: p, policy: policy).run()
            XCTAssertEqual(s.phase, .finished, "\(policy)"); XCTAssertEqual(s.failures, []); XCTAssertEqual(s.skipped, 0)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: tmp + "/dst/src").count, 20, "\(policy)")
            // A repeated copy finds every one of them again.
            let again = CopyEngine(plan: p, policy: policy).run()
            XCTAssertEqual(again.skipped, policy == .overwrite ? 0 : 20, "\(policy)")
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: tmp + "/dst/src").count, 20, "\(policy)")
        }
    }

    /// The lock of a file in Finder is a flag that forbids renaming and removing.
    func testLockedFileIsCopiedWithItsLock() throws {
        try write("src/locked.txt", 5000); try write("src/plain.txt", 10)
        XCTAssertEqual(chflags(tmp + "/src/locked.txt", UInt32(UF_IMMUTABLE)), 0)
        defer { for f in ["/src", "/dst/a/src", "/dst/b/src"] { chflags(tmp + f + "/locked.txt", 0) } }
        for (folder, clone) in [("a", false), ("b", true)] {
            try fm.createDirectory(atPath: tmp + "/dst/" + folder, withIntermediateDirectories: true)
            var p = CopyPlanner.plan(sources: [tmp + "/src"], destination: tmp + "/dst/" + folder, volumes: VolumeInspector.all())
            if clone { try XCTSkipUnless(p.canClone) } else { p.targetVolume = nil }
            let s = CopyEngine(plan: p).run()
            XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.failures, []); XCTAssertEqual(s.metadataWarnings, 0)
            var st = stat()
            XCTAssertEqual(lstat(tmp + "/dst/\(folder)/src/locked.txt", &st), 0)
            XCTAssertEqual(st.st_size, 5000); XCTAssertNotEqual(st.st_flags & UInt32(UF_IMMUTABLE), 0)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: tmp + "/dst/\(folder)/src").sorted(), ["locked.txt", "plain.txt"])
        }
    }

    func testPauseAfterCancelIsIgnored() throws {
        try write("src/big.bin", 600 << 20)
        let e = CopyEngine(plan: plan()), done = expectation(description: "done")
        DispatchQueue.global().async {
            e.run(); done.fulfill()
        }
        waitUntil { e.status.written > 0 }
        e.cancel(); e.setPaused(true)
        wait(for: [done], timeout: 30)
        XCTAssertEqual(e.status.phase, .cancelled); XCTAssertFalse(e.status.paused)
    }

    func testVerificationTellsAnUnreadableCopyFromADifferentOne() throws {
        try write("src/sub/a.bin", 1 << 20); try write("src/b.bin", 200 << 20)
        let e = CopyEngine(plan: plan(), verify: true)
        DispatchQueue.global().async { [tmp] in
            waitUntil { FileManager.default.fileExists(atPath: tmp + "/dst/src/sub/a.bin") }
            e.setPaused(true)
            try? FileManager.default.removeItem(atPath: tmp + "/dst/src/sub/a.bin")
            e.setPaused(false)
        }
        let s = e.run()
        XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.verified, 1); XCTAssertEqual(s.failures.count, 1)
        XCTAssertTrue(s.failures[0].hasPrefix("src/sub/a.bin: Reading failed"), s.failures[0])
    }

    /// A changed file gets a number, which must not be the name of another file of the same copy.
    func testNumberedNameDoesNotCollide() throws {
        for i in 0..<40 { try write("src/f\(i).bin", 100); try write("src/f\(i) 2.bin", 200); try write("dst/src/f\(i).bin", 5) }
        let s = CopyEngine(plan: plan()).run()
        XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.failures, [])
        let names = try fm.contentsOfDirectory(atPath: tmp + "/dst/src")
        XCTAssertEqual(names.count, 120)
        for i in 0..<40 { XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: tmp + "/dst/src/f\(i).bin")).count, 5) }
    }

    func testVerificationFindsChangedCopy() throws {
        // The large file is copied last, which leaves time to change the copy of the small one.
        try write("src/a.bin", 1 << 20); try write("src/b.bin", 200 << 20)
        let e = CopyEngine(plan: plan(), verify: true)
        DispatchQueue.global().async { [tmp] in
            // Changes one copy after it got its name and before it is read again.
            waitUntil { FileManager.default.fileExists(atPath: tmp + "/dst/src/a.bin") }
            e.setPaused(true)
            let f = FileHandle(forWritingAtPath: tmp + "/dst/src/a.bin")
            f?.write(Data([1, 2, 3])); try? f?.close()
            e.setPaused(false)
        }
        let s = e.run()
        XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.verified, 1)
        XCTAssertEqual(s.failures, ["src/a.bin: the copy differs from the source"])
        XCTAssertEqual(e.checksums.entries.map(\.path), ["src/b.bin"])
    }

    func testPauseBeforeStartIsIgnored() throws {
        try write("src/a", 10)
        let e = CopyEngine(plan: plan())
        e.setPaused(true)
        XCTAssertFalse(e.status.paused)
        XCTAssertEqual(e.run().phase, .finished)
    }

    func testAppleDoubleDetection() throws {
        try Data([0, 5, 0x16, 7, 0, 2]).write(to: URL(fileURLWithPath: tmp + "/._a"))
        try Data("A file of the user".utf8).write(to: URL(fileURLWithPath: tmp + "/._b"))
        XCTAssertTrue(CopyPlanner.isAppleDouble(tmp + "/._a"))
        XCTAssertFalse(CopyPlanner.isAppleDouble(tmp + "/._b"))
    }

    private func run(_ tool: String, _ arguments: String...) throws -> (status: Int32, output: String) {
        let p = Process(), pipe = Pipe(); p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments; p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        try p.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return (p.terminationStatus, output)
    }

    /// Uses a small exFAT image, where macOS stores metadata in ._ files.
    func testOmitsMetadataFilesOnExFAT() throws {
        try write("src/folder/plain", 5000); try write("src/folder/tagged", 5000); try write("src/large", 70 << 20)
        try write("src/._mine", 100)  // Not metadata, only a similar name
        setxattr(tmp + "/src/folder/tagged", "com.test.tag", "hello", 5, 0, 0)
        let image = tmp + "/t.dmg", mount = tmp + "/mount"
        try XCTSkipUnless(
            run("/usr/bin/hdiutil", "create", "-size", "300m", "-fs", "ExFAT", "-volname", "T", image).status == 0, "No disk image")
        try XCTSkipUnless(
            run("/usr/bin/hdiutil", "attach", image, "-nobrowse", "-mountpoint", mount).status == 0, "The image could not be attached")
        defer { _ = try? run("/usr/bin/hdiutil", "detach", mount, "-force") }
        try write("src/access", 10)
        XCTAssertEqual(try run("/bin/chmod", "+a", "everyone deny delete", tmp + "/src/access").status, 0)
        defer { _ = try? run("/bin/chmod", "-N", tmp + "/src/access") }
        XCTAssertFalse(supportsExtendedAttributes(mount)); XCTAssertTrue(supportsExtendedAttributes(tmp))

        func copy(to folder: String, metadataFiles: Bool, policy: ConflictPolicy = .smart) throws -> [String] {
            let target = mount + "/" + folder
            try fm.createDirectory(atPath: target, withIntermediateDirectories: true)
            var plan = CopyPlanner.plan(sources: [tmp + "/src"], destination: target, volumes: VolumeInspector.all())
            XCTAssertEqual(plan.splitMetadata.items, folder == "with" && policy == .overwrite ? 0 : 1)  // Only new items count
            XCTAssertEqual(plan.splitMetadata.personal, 0)
            plan.targetVolume = nil
            let s = CopyEngine(plan: plan, policy: policy, verify: true, metadataFiles: metadataFiles).run()
            XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.failures, [])
            // FileManager hides ._ files on exFAT, readdir does not.
            return try run("/usr/bin/find", target, "-name", "._*").output.split(separator: "\n")
                .map { String($0.dropFirst(target.count + 1)) }.sorted()
        }
        // The attribute that macOS adds to every file does not get a ._ file, nor do ACLs, which macOS cannot store there.
        XCTAssertEqual(try copy(to: "with", metadataFiles: true), ["src/._mine", "src/folder/._tagged"])
        XCTAssertEqual(getxattr(mount + "/with/src/folder/tagged", "com.test.tag", nil, 0, 0, 0), 5)
        XCTAssertEqual(try copy(to: "without", metadataFiles: false), ["src/._mine"])
        // Overwriting also removes the metadata of the replaced files.
        XCTAssertFalse(try copy(to: "with", metadataFiles: false, policy: .overwrite).contains("src/folder/._tagged"))
        XCTAssertEqual(
            try Data(contentsOf: URL(fileURLWithPath: mount + "/without/src/._mine")),
            try Data(contentsOf: URL(fileURLWithPath: tmp + "/src/._mine")))
    }

    func testSourcePaths() throws {
        try write("src/folder/a", 10)
        for source in [tmp + "/src", tmp + "/src//"] {
            let p = CopyPlanner.plan(sources: [source], destination: tmp + "/dst", volumes: [])
            XCTAssertEqual(p.directories.map(\.source), [tmp + "/src", tmp + "/src/folder"])
            XCTAssertEqual(p.files.map(\.source), [tmp + "/src/folder/a"])
            XCTAssertEqual(p.files.map(\.relative), ["src/folder/a"])
        }
    }

    func testDiscardedPlanKeepsTotals() throws {
        try write("src/a", 10)
        var p = plan()
        XCTAssertTrue(p.isReady)
        p.discardItems()
        XCTAssertFalse(p.isReady); XCTAssertEqual(p.totalBytes, 10); XCTAssertEqual(p.sources, [tmp + "/src"])
    }

    func testCountsMetadata() throws {
        var m = SplitMetadata()
        func add(_ name: String, _ attribute: String?, _ size: Int = 5) throws {
            try write("src/" + name, 10)
            if let attribute {
                XCTAssertEqual(setxattr(tmp + "/src/" + name, attribute, [UInt8](repeating: 1, count: size), size, 0, 0), 0)
            }
            m.add(tmp + "/src/" + name, cluster: 131_072)
        }
        try add("plain", nil)
        XCTAssertEqual(m, SplitMetadata())
        try add("downloaded", "com.apple.metadata:kMDItemWhereFroms", 100)
        try add("no tags left", "com.apple.metadata:_kMDItemUserTags", 42)
        XCTAssertEqual(m, SplitMetadata(items: 2, personal: 0, bytes: 2 * 131_072))
        try add("tagged", "com.apple.metadata:_kMDItemUserTags", 60)
        try add("fork", "com.apple.ResourceFork", 200_000)
        XCTAssertEqual(m, SplitMetadata(items: 4, personal: 2, bytes: 5 * 131_072))
        XCTAssertEqual(plan().splitMetadata, SplitMetadata(), "APFS stores metadata itself")
    }

    func testAsksOnlyWhenMetadataMatters() {
        func asks(content: Int64, metadata: Int64, free: Int64 = 1 << 40) -> Bool {
            var p = CopyPlan()
            p.allocatedBytes = content
            p.splitMetadata = SplitMetadata(items: 1, bytes: metadata)
            p.targetVolume = VolumeInfo(
                path: "/Volumes/T", name: "T", kind: .external, fileSystem: "exfat", total: 1 << 40, available: free, blockSize: 131_072,
                readOnly: false, bsdName: nil, wholeDisk: nil, model: nil, protocolName: "", link: nil, portKey: nil, usb: nil,
                viaHub: false, uuid: nil)
            return p.shouldAskAboutMetadata
        }
        XCTAssertTrue(asks(content: 200_000_000, metadata: 150_000_000))
        XCTAssertFalse(asks(content: 200_000_000, metadata: 50_000_000), "Too little space to matter")
        XCTAssertFalse(asks(content: 100_000_000_000, metadata: 150_000_000), "A small share of a large copy")
        XCTAssertTrue(asks(content: 900, metadata: 200, free: 1000), "Only fits without metadata")
        XCTAssertFalse(asks(content: 900, metadata: 0, free: 1000))
    }

    /// Volumes with extended attributes keep the metadata, whatever the setting.
    func testMetadataIsKeptOnAPFS() throws {
        try write("src/a", 10); setxattr(tmp + "/src/a", "com.test.tag", "hello", 5, 0, 0)
        XCTAssertEqual(CopyEngine(plan: plan(), metadataFiles: false).run().phase, .finished)
        XCTAssertEqual(getxattr(tmp + "/dst/src/a", "com.test.tag", nil, 0, 0, 0), 5)
    }

    /// Plain files use the fast path for metadata, others the complete one. Neither may lose anything.
    func testMetadataWithoutClone() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("diskeed-meta-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let src = root.appendingPathComponent("src"), out = root.appendingPathComponent("out"), fm = FileManager.default
        try fm.createDirectory(at: src, withIntermediateDirectories: true);
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let born = Date(timeIntervalSince1970: 1_500_000_000), changed = Date(timeIntervalSince1970: 1_600_000_000)
        for n in ["plain", "tagged", "readonly"] { try Data(repeating: 7, count: 5000).write(to: src.appendingPathComponent(n)) }
        XCTAssertEqual(setxattr(src.appendingPathComponent("tagged").path, "user.note", "hi", 2, 0, 0), 0)
        for n in ["plain", "tagged", "readonly"] {
            try fm.setAttributes(
                [.creationDate: born, .modificationDate: changed, .posixPermissions: n == "readonly" ? 0o444 : 0o640],
                ofItemAtPath: src.appendingPathComponent(n).path)
        }
        try fm.setAttributes([.modificationDate: changed], ofItemAtPath: src.path)
        var plan = CopyPlanner.plan(sources: [src.path], destination: out.path, volumes: VolumeInspector.all())
        plan.targetVolume = nil  // Prevents cloning, which forces a byte-by-byte copy
        XCTAssertFalse(plan.canClone)
        let s = CopyEngine(plan: plan).run()
        XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.failures, []); XCTAssertEqual(s.cloned, 0)
        for n in ["plain", "tagged", "readonly"] {
            let a = try fm.attributesOfItem(atPath: out.appendingPathComponent("src/\(n)").path)
            XCTAssertEqual(a[.creationDate] as? Date, born, n); XCTAssertEqual(a[.modificationDate] as? Date, changed, n)
            XCTAssertEqual(a[.posixPermissions] as? Int, n == "readonly" ? 0o444 : 0o640, n)
        }
        var b = [UInt8](repeating: 0, count: 8)
        XCTAssertEqual(getxattr(out.appendingPathComponent("src/tagged").path, "user.note", &b, 8, 0, 0), 2)
        XCTAssertEqual(try fm.attributesOfItem(atPath: out.appendingPathComponent("src").path)[.modificationDate] as? Date, changed)
    }
}
