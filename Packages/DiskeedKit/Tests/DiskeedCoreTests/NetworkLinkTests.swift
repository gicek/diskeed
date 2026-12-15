import XCTest

@testable import DiskeedCore

final class NetworkLinkTests: XCTestCase {
    func testWiFiModes() {
        XCTAssertEqual(NetworkLink.wifiMode(6, band: 2), "Wi-Fi 6")
        XCTAssertEqual(NetworkLink.wifiMode(6, band: 3), "Wi-Fi 6E")
        XCTAssertEqual(NetworkLink.wifiMode(7, band: 3), "Wi-Fi 7")
        XCTAssertNil(NetworkLink.wifiMode(0, band: 0))
        XCTAssertNil(NetworkLink.wifiMode(99, band: 2), "A later mode is not guessed")
    }

    func testServerName() {
        XCTAssertEqual(NetworkLink.serverName("//nas._smb._tcp.local/home"), "nas")
        XCTAssertEqual(NetworkLink.serverName("//My%20NAS._smb._tcp.local/home"), "My NAS")
        XCTAssertEqual(NetworkLink.serverName("//nas.local/home"), "nas")
        XCTAssertEqual(NetworkLink.serverName("//192.0.2.1:4450/home"), "192.0.2.1:4450")
        XCTAssertNil(NetworkLink.serverName("nas:/export"))
    }

    func testServerAddress() {
        func address(_ channels: String) -> String? {
            NetworkLink.serverAddress(Data(#"{"\/Volumes\/home": {"multi_channel_status": {\#(channels)}}}"#.utf8))
        }
        XCTAssertEqual(
            address(#""1": {"flags": [], "server_inet": "192.0.2.1"}, "2": {"flags": ["main"], "server_inet": "192.0.2.2"}"#), "192.0.2.2")
        XCTAssertEqual(address(#""1": {"server_inet": "2001:db8::1"}"#), "2001:db8::1")
        XCTAssertNil(address(""))
        XCTAssertNil(NetworkLink.serverAddress(Data("no session".utf8)))
    }

    func testSession() {
        let text = """
            SHARE      ATTRIBUTE TYPE                VALUE
            ==============================================
            home
                       SMB_VERSION                   SMB_3.1.1
                       SMB_CURR_ENCRYPT_ALGORITHM    OFF
            """
        XCTAssertEqual(NetworkLink.session(text).version, "SMB 3.1.1"); XCTAssertEqual(NetworkLink.session(text).isEncrypted, false)
        XCTAssertEqual(NetworkLink.session(text.replacingOccurrences(of: "OFF", with: "AES_128_GCM")).isEncrypted, true)
        XCTAssertNil(NetworkLink.session("").version); XCTAssertNil(NetworkLink.session("").isEncrypted)
    }

    func testCeiling() {
        let l = NetworkLink(interface: "en5", interfaceName: "LAN", medium: .ethernet, bitsPerSecond: 2.5e9, server: "nas")
        XCTAssertEqual(l.ceiling, 312.5e6)
    }
}
