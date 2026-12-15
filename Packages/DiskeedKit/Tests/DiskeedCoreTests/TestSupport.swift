import XCTest
@testable import DiskeedCore

/// Waits for a state instead of a fixed time, so that a busy Mac does not fail a test.
func waitUntil(_ condition: () -> Bool) {
    let end = Date().addingTimeInterval(20)
    while !condition(), Date() < end { usleep(1000) }
}

/// Gives every test its own temporary folder and removes it afterwards.
class DiskTestCase: XCTestCase {
    var tmp = ""

    let fm = FileManager.default

    override func setUpWithError() throws {
        let t = NSTemporaryDirectory() + "diskeed-test-" + UUID().uuidString
        try fm.createDirectory(atPath: t, withIntermediateDirectories: true)
        var b = [CChar](repeating: 0, count: Int(PATH_MAX)); realpath(t, &b)
        tmp = String(cBuffer: b)
        for d in ["src", "dst"] { try fm.createDirectory(atPath: tmp + "/" + d, withIntermediateDirectories: true) }
    }

    override func tearDown() { try? fm.removeItem(atPath: tmp) }

    func write(_ rel: String, _ size: Int) throws {
        let p = tmp + "/" + rel
        try fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        var d = Data(count: size)
        if size > 0 { d.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, size) } }
        try d.write(to: URL(fileURLWithPath: p))
    }

    func makeTree() throws {
        try write("src/données/empty", 0)
        try write("src/données/small file.txt", 1234)
        try write("src/sizes/exactly 1M", 1 << 20)
        try write("src/sizes/exactly 4M", 4 << 20)
        try write("src/sizes/large.bin", (9 << 20) + 77)
        for i in 0..<300 { try write("src/many/\(i % 7)/f\(i)", i * 13) }
        try fm.createDirectory(atPath: tmp + "/src/empty folder", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: tmp + "/src/link", withDestinationPath: "sizes/large.bin")
        try fm.createSymbolicLink(atPath: tmp + "/src/broken", withDestinationPath: "missing")
        chmod(tmp + "/src/données/small file.txt", 0o640)
        setxattr(tmp + "/src/données/small file.txt", "com.test.tag", "hello", 5, 0, 0)
        var t = [timeval(tv_sec: 1_600_000_000, tv_usec: 0), timeval(tv_sec: 1_600_000_000, tv_usec: 0)]
        utimes(tmp + "/src/sizes/large.bin", &t); utimes(tmp + "/src/many", &t)
    }

    /// Without volume information, the engine copies the data instead of cloning.
    func plan(_ clone: Bool = false) -> CopyPlan {
        var p = CopyPlanner.plan(sources: [tmp + "/src"], destination: tmp + "/dst", volumes: VolumeInspector.all())
        if !clone { p.targetVolume = nil }
        return p
    }

    func assertIdentical() throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/diff")
        p.arguments = ["-r", "--no-dereference", tmp + "/src", tmp + "/dst/src"]
        p.standardOutput = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "The contents differ")
    }

    func assertNoParts() {
        let left = fm.enumerator(atPath: tmp + "/dst")!.compactMap { $0 as? String }.filter { $0.hasSuffix(CopyEngine.partSuffix) }
        XCTAssertEqual(left, [])
    }

    /// Returns whether the command succeeded.
    func hdiutil(_ arguments: String...) -> Bool {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    func du(_ p: String) -> Int64 {
        let r = Process(), o = Pipe(); r.executableURL = URL(fileURLWithPath: "/usr/bin/du"); r.arguments = ["-skx", p]
        r.standardOutput = o; try! r.run(); r.waitUntilExit()
        return Int64(String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\t")[0])! * 1024
    }
}
