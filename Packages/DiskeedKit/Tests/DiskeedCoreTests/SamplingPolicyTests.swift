import XCTest
@testable import DiskeedCore

final class SamplingPolicyTests: XCTestCase {
    func testVisibleValuesStayCurrent() {
        XCTAssertEqual(SamplingPolicy.hardwareInterval(onScreen: true, busy: false), 3)
        XCTAssertEqual(SamplingPolicy.processInterval(onScreen: true), 1)
    }

    func testHiddenAndIdleReadsLessOften() {
        XCTAssertGreaterThan(SamplingPolicy.hardwareInterval(onScreen: false, busy: false), 3)
        XCTAssertGreaterThan(SamplingPolicy.processInterval(onScreen: false), 1)
    }

    func testWorkKeepsTheHardwareCurrentWithoutAWindow() {
        XCTAssertEqual(
            SamplingPolicy.hardwareInterval(onScreen: false, busy: true), SamplingPolicy.hardwareInterval(onScreen: true, busy: true))
    }
}
