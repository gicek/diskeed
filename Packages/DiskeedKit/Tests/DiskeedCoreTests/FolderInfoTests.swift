import XCTest
@testable import DiskeedCore

final class FolderInfoTests: DiskTestCase {
    func testFolderInfo() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("diskeed-info-\(UUID().uuidString)"),
            fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appendingPathComponent("süb/deep"), withIntermediateDirectories: true)
        try Data(count: 50_000).write(to: root.appendingPathComponent("süb/deep/a.JPG"))
        try Data(count: 9_000).write(to: root.appendingPathComponent("b.pdf"))
        try Data(count: 10).write(to: root.appendingPathComponent(".hidden"))
        try fm.linkItem(at: root.appendingPathComponent("b.pdf"), to: root.appendingPathComponent("süb/b2.pdf"))
        let i = FolderInfo(paths: [root.path]); i.run()
        let s = i.summary
        XCTAssertTrue(s.finished); XCTAssertEqual(s.files, 4); XCTAssertEqual(s.folders, 2)
        XCTAssertEqual(s.logical, 59_010, "Hard links count once")
        XCTAssertEqual(s.largest.first?.name, "süb"); XCTAssertEqual(s.children.count, 3)
        XCTAssertEqual(s.children.reduce(0) { $0 + $1.allocated }, s.allocated); XCTAssertEqual(s.kinds.reduce(0, +), s.allocated)
        XCTAssertGreaterThanOrEqual(s.kinds[FolderSummary.Kind.image.rawValue], 50_000)
        try Data(count: 4096).write(to: root.appendingPathComponent("._b.pdf"))
        let j = FolderInfo(paths: [root.path]); j.run()
        XCTAssertEqual(j.summary.files, 4, "Accompanying ._ files are not counted"); XCTAssertGreaterThan(j.summary.allocated, s.allocated)
        let one = FolderInfo(paths: [root.path + "/b.pdf", root.path + "/süb"]); one.run()
        XCTAssertEqual(one.summary.files, 3); XCTAssertEqual(one.summary.children.count, 2)
    }

    func testVolumeKinds() {
        let d = "/System/Volumes/Data"
        XCTAssertEqual(FolderInfo.kind(d + "/Applications"), .app); XCTAssertEqual(FolderInfo.kind(d + "/private"), .system)
        XCTAssertNil(FolderInfo.kind(d + "/Users")); XCTAssertNil(FolderInfo.kind(d + "/Users/me"));
        XCTAssertNil(FolderInfo.kind(d + "/Users/me/Library2"))
        XCTAssertEqual(FolderInfo.kind(d + "/Users/me/Library"), .system); XCTAssertEqual(FolderInfo.kind("/Volumes/X/Tool.app"), .app)
        XCTAssertNil(FolderInfo.kind("/Volumes/X/Library"))
        XCTAssertEqual(FolderInfo.kind("/Volumes/X/.Trashes"), .trash); XCTAssertEqual(FolderInfo.kind("/Volumes/X/.fseventsd"), .system)
        XCTAssertEqual(FolderInfo.kind("/Volumes/X/a/node_modules"), .code); XCTAssertEqual(FolderInfo.kind(d + "/Users/me/.cargo"), .code)
        XCTAssertEqual(FolderSummary.Kind.of("a.ts"), .code); XCTAssertEqual(FolderSummary.Kind.of("a.ts", size: 50_000_000), .video)
        XCTAssertEqual(FolderSummary.Kind.allCases.count, FolderSummary().kinds.count)
    }

    /// Saved breakdowns store the kinds by position, so the order is part of the format.
    func testKindOrderIsStable() {
        XCTAssertEqual(
            FolderSummary.Kind.allCases,
            [.image, .video, .audio, .document, .archive, .code, .app, .system, .sidecar, .trash, .other])
        XCTAssertEqual(FolderSummary.Kind.allCases.map(\.rawValue), Array(0..<11))
    }
}
