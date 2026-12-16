import XCTest
@testable import DiskeedCore

final class SamplingPolicyTests: XCTestCase {
    func testVisibleValuesStayCurrent() {
        XCTAssertEqual(SamplingPolicy.hardwareInterval(onScreen: true, busy: false), 3)
        XCTAssertEqual(SamplingPolicy.processInterval(listShown: true), 1)
    }

    func testHiddenAndIdleReadsLessOften() {
        XCTAssertGreaterThan(SamplingPolicy.hardwareInterval(onScreen: false, busy: false), 3)
        XCTAssertGreaterThan(SamplingPolicy.processInterval(listShown: false), 1)
    }

    func testWorkKeepsTheHardwareCurrentWithoutAWindow() {
        XCTAssertEqual(
            SamplingPolicy.hardwareInterval(onScreen: false, busy: true), SamplingPolicy.hardwareInterval(onScreen: true, busy: true))
    }
}
