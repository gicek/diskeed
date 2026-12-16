import XCTest

@testable import DiskeedCore

final class ConnectionNoticeTests: XCTestCase {
    func testOnlyDisksThatWereAttachedCanBeEjected() {
        XCTAssertTrue(volume("/Volumes/A").canEject); XCTAssertTrue(volume("/Volumes/A", kind: .network).canEject)
        XCTAssertTrue(volume("/Volumes/A", kind: .diskImage).canEject)
        XCTAssertFalse(volume("/Volumes/A", kind: .internalDisk).canEject); XCTAssertFalse(volume("/", kind: .external).canEject)
    }

    private func volume(_ path: String, uuid: String? = "U", kind: VolumeInfo.Kind = .external, bits: Double = 480e6) -> VolumeInfo {
        let usb = USBDevice(
            id: 1, name: "", vendor: "", vendorID: nil, productID: nil, linkBitsPerSecond: bits, usbVersion: 0x0320, locationID: 0,
            portKey: nil, isHub: false, isStorage: true, depth: 0)
        return VolumeInfo(
            path: path, name: "X", kind: kind, fileSystem: "apfs", total: 1000, available: 500, blockSize: 4096, readOnly: false,
            bsdName: "disk9s1", wholeDisk: "disk9", model: nil, protocolName: "UAS", link: .usb(bits), portKey: nil, usb: usb,
            viaHub: false,
            uuid: uuid)
    }

    func testToldOncePerConnection() {
        let slow = volume("/Volumes/X")
        let first = ConnectionNotices.due([slow], history: [], known: nil)
        XCTAssertEqual(first.notices.count, 1, "Connected while the app did not run"); XCTAssertEqual(first.known.count, 1)
        let again = ConnectionNotices.due([slow], history: [], known: nil, told: first.known)
        XCTAssertEqual(again.notices, [], "Told in the last run and still connected"); XCTAssertEqual(again.known, first.known)
        XCTAssertEqual(
            ConnectionNotices.due([slow], history: [], known: [], told: first.known).notices.count, 1,
            "Only the first look uses the saved keys")

        let connected = ConnectionNotices.due([slow], history: [], known: [])
        XCTAssertEqual(connected.notices.map(\.volumeID), ["/Volumes/X"])
        XCTAssertEqual(connected.notices.first?.key, "U|downgradedToUSB2|USB 2.0")
        let detail = connected.notices.first?.detail ?? ""
        XCTAssertTrue(detail.hasPrefix("Try another cable"), "Only the first lines are on screen, so the advice comes first")
        XCTAssertTrue(detail.contains(Fmt.rate(440e6))); XCTAssertFalse(detail.contains("480 Mbps"), "The title says that already")
        XCTAssertEqual(
            ConnectionNotices.due([slow], history: [], known: connected.known).notices, [], "Not again while it lasts")

        let gone = ConnectionNotices.due([], history: [], known: connected.known)
        XCTAssertEqual(gone.known, [])
        XCTAssertEqual(ConnectionNotices.due([slow], history: [], known: gone.known).notices.count, 1, "Again when it returns")
    }

    func testOnlyWhatAnotherCableFixes() {
        XCTAssertEqual(ConnectionNotices.due([volume("/Volumes/X", bits: 10e9)], history: [], known: []).notices, [])
        XCTAssertEqual(ConnectionNotices.due([volume("/Volumes/X", kind: .internalDisk)], history: [], known: []).notices, [])
        var past = BenchmarkResult()
        past.volumeKey = "U|USB 3.2 Gen 2"; past.linkName = "USB 3.2 Gen 2"; past.seqRead = 900e6
        let found = ConnectionNotices.due([volume("/Volumes/X", bits: 5e9)], history: [past], known: []).notices
        XCTAssertEqual(found.map(\.key), ["U|fasterElsewhere|USB 3.2 Gen 1"])
        XCTAssertEqual(
            ConnectionNotices.due([volume("/Volumes/Y", uuid: nil)], history: [], known: []).notices.first?.key,
            "/Volumes/Y|downgradedToUSB2|USB 2.0")
    }
}
