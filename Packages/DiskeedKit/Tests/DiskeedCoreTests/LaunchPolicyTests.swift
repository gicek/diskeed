import XCTest
@testable import DiskeedCore

final class LaunchPolicyTests: XCTestCase {
    func testOrdinaryLaunchShowsMainWindow() {
        XCTAssertTrue(LaunchPolicy.showsMainWindow(byRequest: false, atLogin: false, menuBarItem: true))
        XCTAssertTrue(LaunchPolicy.showsMainWindow(byRequest: false, atLogin: false, menuBarItem: false))
    }

    func testLaunchAtLoginStaysInMenuBar() {
        XCTAssertFalse(LaunchPolicy.showsMainWindow(byRequest: false, atLogin: true, menuBarItem: true))
    }

    func testLaunchAtLoginWithoutMenuBarItemShowsMainWindow() {
        XCTAssertTrue(LaunchPolicy.showsMainWindow(byRequest: false, atLogin: true, menuBarItem: false))
    }

    func testRequestDecidesItself() {
        XCTAssertFalse(LaunchPolicy.showsMainWindow(byRequest: true, atLogin: false, menuBarItem: false))
        XCTAssertFalse(LaunchPolicy.showsMainWindow(byRequest: true, atLogin: true, menuBarItem: false))
    }
}
