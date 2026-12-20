import XCTest

@testable import DiskeedCore

final class ChecksumManifestTests: XCTestCase {
    private let a = String(repeating: "a", count: 64), b = String(repeating: "0b", count: 32)

    func testTextAndBack() throws {
        let list = ChecksumManifest([
            .init(path: "src/données/small file.txt", digest: a), .init(path: "src/back\\slash", digest: b),
            .init(path: "src/two\nlines", digest: a), .init(path: "src/ leading space", digest: b),
        ])
        let text = list.text
        XCTAssertTrue(text.hasPrefix(a + "  src/données/small file.txt\n"))
        XCTAssertTrue(text.contains("\\" + b + "  src/back\\\\slash\n")); XCTAssertTrue(text.contains("\\" + a + "  src/two\\nlines\n"))
        XCTAssertEqual(try ChecksumManifest(text: text), list)
    }

    func testReadsOtherTools() throws {
        let text = "\u{FEFF}# made elsewhere\r\n\(a.uppercased()) *./one.bin\r\n\nSHA256 (two (2).txt) = \(b)\n"
        XCTAssertEqual(
            try ChecksumManifest(text: text).entries, [.init(path: "one.bin", digest: a), .init(path: "two (2).txt", digest: b)])
        XCTAssertEqual(try ChecksumManifest(text: "").entries, [])
    }

    func testRejectsOtherContent() {
        for text in ["hello", a + " name", String(a.dropLast()) + "  name", a + "  ", "\(a)  ok\nd41d8cd98f00b204e9800998ecf8427e  md5"] {
            XCTAssertThrowsError(try ChecksumManifest(text: text), text)
        }
        XCTAssertThrowsError(try ChecksumManifest(text: "\(a)  ok\nbad")) {
            XCTAssertEqual($0 as? ChecksumManifest.Malformed, .init(line: 2))
        }
    }
}

final class VerifierTests: DiskTestCase {
    private func copyTree() throws {
        try makeTree()
        XCTAssertEqual(CopyEngine(plan: plan()).run().phase, .finished)
    }

    private func compare() -> VerifyStatus { Verifier(.compare(Verifier.Pair.pairs([tmp + "/src"], in: tmp + "/dst"))).run() }

    private func overwrite(_ rel: String, at offset: UInt64, _ bytes: [UInt8]) throws {
        let h = try FileHandle(forUpdating: URL(fileURLWithPath: tmp + "/" + rel))
        try h.seek(toOffset: offset); try h.write(contentsOf: Data(bytes)); try h.close()
    }

    func testCopyIsIdentical() throws {
        try copyTree()
        let s = compare()
        XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.problems, [])
        // 305 files and two links.
        XCTAssertEqual(s.identical, 307); XCTAssertEqual(s.filesDone, 307); XCTAssertEqual(s.bytesDone, s.bytesTotal)
        XCTAssertGreaterThan(s.bytesTotal, 14 << 20)
    }

    func testFindsEveryKindOfDifference() throws {
        try copyTree()
        try write("src/.DS_Store", 10); try write("src/many/.DS_Store", 10)
        let large = tmp + "/dst/src/sizes/large.bin"
        let size = try XCTUnwrap(fm.attributesOfItem(atPath: large)[.size] as? Int)
        let byte = try XCTUnwrap(FileHandle(forReadingAtPath: large)).readData(ofLength: size).last ?? 0
        try overwrite("dst/src/sizes/large.bin", at: UInt64(size - 1), [byte ^ 1])
        try fm.removeItem(atPath: tmp + "/dst/src/many/3/f3")
        try fm.removeItem(atPath: tmp + "/dst/src/many/5")
        try write("dst/src/données/small file.txt", 1235)
        try fm.removeItem(atPath: tmp + "/dst/src/link");
        try fm.createSymbolicLink(atPath: tmp + "/dst/src/link", withDestinationPath: "elsewhere")
        chmod(tmp + "/dst/src/sizes/exactly 1M", 0)
        defer { chmod(tmp + "/dst/src/sizes/exactly 1M", 0o644) }
        try write("dst/src/extra", 5)

        let s = compare()
        XCTAssertEqual(s.phase, .finished)
        let found = Dictionary(grouping: s.problems, by: \.kind).mapValues { Set($0.map(\.path)) }
        XCTAssertEqual(found[.different], ["src/sizes/large.bin", "src/données/small file.txt", "src/link"])
        XCTAssertEqual(found[.unreadable], ["src/sizes/exactly 1M"])
        // i % 7 == 5 for 43 of 300 files, and one more.
        XCTAssertEqual(s.missing, 44); XCTAssertTrue(found[.missing]?.contains("src/many/3/f3") ?? false)
        XCTAssertEqual(s.skipped, 2, "Files that a transfer leaves out are not missing")
        XCTAssertEqual(s.identical, 307 - 3 - 1 - 44); XCTAssertEqual(s.bytesDone, s.bytesTotal)
        XCTAssertTrue(s.problems.first { $0.path.hasSuffix("small file.txt") }?.detail?.contains(Fmt.count(1235)) ?? false)
    }

    func testChecksumsMatchShasum() throws {
        try makeTree()
        try write("src/odd/back\\slash", 100)
        let v = Verifier(.digest([tmp + "/src"]))
        XCTAssertEqual(v.run().phase, .finished)
        let list = try XCTUnwrap(v.manifest)
        XCTAssertEqual(list.entries.count, 306); XCTAssertEqual(v.status.skipped, 2, "Links have no content of their own")
        XCTAssertEqual(list.entries.map(\.path), list.entries.map(\.path).sorted())
        let file = tmp + "/list.sha256"
        try list.text.write(toFile: file, atomically: true, encoding: .utf8)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shasum"); p.arguments = ["-a", "256", "-c", file, "--status"]
        p.currentDirectoryURL = URL(fileURLWithPath: tmp)
        try p.run(); p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "shasum accepts the list")

        XCTAssertEqual(Verifier(.check(manifest: file, folder: tmp)).run().identical, 306)
    }

    func testChecksAgainstAList() throws {
        try copyTree()
        let v = Verifier(.digest([tmp + "/src"]))
        v.run()
        let file = tmp + "/list.sha256"
        try XCTUnwrap(v.manifest).text.write(toFile: file, atomically: true, encoding: .utf8)
        try overwrite("dst/src/sizes/exactly 4M", at: 1 << 20, [1, 2, 3])
        try fm.removeItem(atPath: tmp + "/dst/src/many/0/f0")
        let entry = try XCTUnwrap(v.manifest?.entries.first)
        try (v.manifest!.text + ChecksumManifest([.init(path: "src/.DS_Store", digest: entry.digest)]).text).write(
            toFile: file, atomically: true, encoding: .utf8)
        let s = Verifier(.check(manifest: file, folder: tmp + "/dst")).run()
        XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.identical, 303); XCTAssertEqual(s.skipped, 1, "Left out by a transfer")
        XCTAssertEqual(s.problems.map(\.path).sorted(), ["src/many/0/f0", "src/sizes/exactly 4M"])
        XCTAssertEqual(s.different, 1); XCTAssertEqual(s.missing, 1)

        try "not a list".write(toFile: file, atomically: true, encoding: .utf8)
        let bad = Verifier(.check(manifest: file, folder: tmp + "/dst")).run()
        XCTAssertEqual(bad.phase, .failed); XCTAssertNotNil(bad.fatal)
        XCTAssertEqual(Verifier(.check(manifest: tmp + "/none", folder: tmp)).run().phase, .failed)
    }

    func testSingleFilesAndMissingOriginals() throws {
        try write("src/a.bin", 3 << 20); try write("dst/a.bin", 3 << 20)
        try fm.copyItem(atPath: tmp + "/src/a.bin", toPath: tmp + "/dst/same.bin")
        XCTAssertEqual(Verifier(.compare([.init(original: tmp + "/src/a.bin", copy: tmp + "/dst/same.bin")])).run().identical, 1)
        let s = Verifier(.compare(Verifier.Pair.pairs([tmp + "/src/a.bin", tmp + "/src/none"], in: tmp + "/dst/"))).run()
        XCTAssertEqual(s.different, 1, "The same size, other content"); XCTAssertEqual(s.missing, 1); XCTAssertEqual(s.identical, 0)
        XCTAssertNil(Verifier(.compare([])).manifest, "Not before it ran")
        let none = Verifier(.compare([]))
        XCTAssertEqual(none.run().phase, .finished); XCTAssertEqual(none.status.filesTotal, 0)
    }

    /// The name of an item is its path in the results, so two items with one name cannot be told apart.
    func testRefusesItemsWithTheSameName() throws {
        try write("src/a/x.bin", 10); try write("src/b/x.bin", 10)
        let v = Verifier(.digest([tmp + "/src/a/x.bin", tmp + "/src/b/x.bin/"]))
        XCTAssertEqual(v.run().phase, .failed); XCTAssertNotNil(v.status.fatal)
        let again = Verifier(.digest([tmp + "/src/a/x.bin"]))
        again.run()
        XCTAssertEqual(again.run().filesTotal, 1, "A second run starts over")
    }

    func testNeverChangesEitherSide() throws {
        try copyTree()
        func stamps() throws -> [String: Date] {
            var out: [String: Date] = [:]
            for case let p as String in fm.enumerator(atPath: tmp)! {
                out[p] = try fm.attributesOfItem(atPath: tmp + "/" + p)[.modificationDate] as? Date
            }
            return out
        }
        let before = try stamps()
        _ = compare()
        XCTAssertEqual(try stamps(), before)
    }

    func testCancel() throws {
        try write("src/big", 64 << 20); try fm.copyItem(atPath: tmp + "/src/big", toPath: tmp + "/dst/big")
        let v = Verifier(.compare(Verifier.Pair.pairs([tmp + "/src/big"], in: tmp + "/dst")))
        v.cancel()
        XCTAssertEqual(v.run().phase, .cancelled); XCTAssertNil(v.manifest)
    }
}
