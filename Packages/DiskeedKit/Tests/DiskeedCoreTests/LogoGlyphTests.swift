import CoreGraphics
import XCTest

@testable import DiskeedCore

final class LogoGlyphTests: XCTestCase {
    func testGlyphFillsTheDiskAndCutsOutTheGauge() {
        let rect = CGRect(x: 10, y: 20, width: 100, height: 100), p = LogoGlyph.path(in: rect)
        let box = p.boundingBoxOfPath
        XCTAssertEqual(box.minX, 10, accuracy: 0.5)
        XCTAssertEqual(box.maxY, 120, accuracy: 0.5)
        XCTAssertEqual(box.width, 100, accuracy: 0.5)
        XCTAssertEqual(box.height, 100, accuracy: 0.5)
        func filled(_ x: Double, _ y: Double) -> Bool { p.contains(CGPoint(x: 60 + x, y: 70 + y), using: .winding) }
        XCTAssertTrue(filled(0, -45), "below the hub, between the ends of the gauge")
        XCTAssertTrue(filled(0, 47), "the rim")
        XCTAssertFalse(filled(0, 0), "the hub")
        XCTAssertFalse(filled(0, 35), "the gauge at its top")
        XCTAssertFalse(filled(cos(.pi * 42 / 180) * 15, sin(.pi * 42 / 180) * 15), "the needle")
        XCTAssertTrue(filled(-25, 0), "the face left of the hub")
    }
}
