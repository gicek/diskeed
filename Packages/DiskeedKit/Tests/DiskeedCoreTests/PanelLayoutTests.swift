import XCTest

@testable import DiskeedCore

final class PanelLayoutTests: XCTestCase {
    private func volume(_ path: String, uuid: String?, kind: VolumeInfo.Kind = .external) -> VolumeInfo {
        VolumeInfo(
            path: path, name: (path as NSString).lastPathComponent, kind: kind, fileSystem: "apfs", total: 1000, available: 500,
            blockSize: 4096, readOnly: false, bsdName: nil, wholeDisk: nil, model: nil, protocolName: "", link: nil, portKey: nil,
            usb: nil, viaHub: false, uuid: uuid)
    }

    func testSmallModulesShareARow() {
        let layout = PanelLayout([
            .init(.throughput, .small), .init(.attention, .small), .init(.eject, .small), .init(.disks), .init(.ports, .small),
        ])
        XCTAssertEqual(layout.rows.map { $0.map(\.kind) }, [[.throughput, .attention], [.eject], [.disks], [.ports]])
    }

    func testSizesFollowTheKind() {
        XCTAssertEqual(PanelModule(.apps, .small).size, .wide, "A list needs the whole width")
        XCTAssertEqual(PanelModule(.throughput).size, .small)
        XCTAssertNil(PanelModule(.throughput, volume: "U").volume, "Only modules of a volume keep one")
        XCTAssertEqual(PanelModule(.apps, rows: 5).rowCount, 4, "Not a choice, so the default")
        XCTAssertEqual(PanelModule(.apps, rows: 6).rowCount, 6)
        XCTAssertNil(PanelModule(.disks, rows: 6).rows)
    }

    func testFindsTheVolumeByUUIDAndThenByPath() {
        let a = volume("/Volumes/A", uuid: "UA"), b = volume("/Volumes/B 1", uuid: "UB"), c = volume("/Volumes/C", uuid: nil)
        let all = [volume("/", uuid: "UR", kind: .internalDisk), a, b, c]
        XCTAssertEqual(PanelModule(.disk, volume: "UB").volume(in: all)?.path, "/Volumes/B 1", "Mounted under another name")
        XCTAssertEqual(PanelModule(.disk, volume: "/Volumes/C").volume(in: all)?.path, "/Volumes/C")
        XCTAssertNil(PanelModule(.disk, volume: "/Volumes/A").volume(in: all), "A path does not stand for a disk with a UUID")
        XCTAssertNil(PanelModule(.disk, volume: "UX").volume(in: all), "Not connected")
        XCTAssertEqual(PanelModule(.disk).volume(in: all)?.path, "/Volumes/A", "Without a choice, the first external disk")
        XCTAssertNil(PanelModule(.disk).volume(in: [all[0]]), "The startup disk only when it is chosen")
        XCTAssertEqual(PanelModule(.disk, volume: "UR").volume(in: all)?.path, "/")
    }

    func testModulesOnlyShowVolumesTheyCanDescribe() {
        let image = volume("/Volumes/I", uuid: "UI", kind: .diskImage), server = volume("/Volumes/S", uuid: "US", kind: .network)
        XCTAssertNil(PanelModule(.benchmark, volume: "UI").volume(in: [image]))
        XCTAssertNil(PanelModule(.connection, volume: "US").volume(in: [server]))
        XCTAssertEqual(PanelModule(.disk, volume: "UI").volume(in: [image])?.path, "/Volumes/I")
        XCTAssertEqual(PanelModule(.network).volume(in: [image, server])?.path, "/Volumes/S")
        XCTAssertNil(PanelModule(.network, volume: "UI").volume(in: [image, server]))
    }

    func testEditing() {
        var layout = PanelLayout.standard
        XCTAssertFalse(layout.add(.init(.disks)), "Shown once already")
        XCTAssertTrue(layout.add(.init(.disk, volume: "UA")))
        XCTAssertTrue(layout.add(.init(.disk, volume: "UB"), before: layout.modules[0].id))
        XCTAssertEqual(layout.modules.map(\.kind), [.disk, .transfers, .disks, .apps, .disk])
        let first = layout.modules[0].id, last = layout.modules[4].id
        layout.move(first, before: nil)
        XCTAssertEqual(layout.modules.last?.id, first)
        layout.move(first, before: last)
        XCTAssertEqual(layout.modules.map(\.id).suffix(2), [first, last])
        layout.shift(last, by: -10)
        XCTAssertEqual(layout.modules.first?.id, last)
        layout.update(last) {
            $0.size = .wide; $0.kind = .apps; $0.rows = 6
        }
        XCTAssertEqual(layout.modules[0].kind, .apps)
        XCTAssertNil(layout.modules[0].volume, "A list of apps has no volume")
        XCTAssertEqual(layout.modules[0].rows, 6)
        layout.remove(last)
        XCTAssertEqual(layout.modules.count, 4)
    }

    func testReadsWhatItSavedAndSkipsUnknownKinds() throws {
        let layout = PanelLayout.preset(.externalDisks)
        XCTAssertEqual(PanelLayout.decode(layout.encoded()), layout)
        XCTAssertEqual(PanelLayout.decode(nil), .standard)
        XCTAssertEqual(PanelLayout.decode(Data("garbage".utf8)), .standard)
        let id = UUID()
        let saved = """
            [{"id":"\(UUID().uuidString)","kind":"weather","size":"small"},
             {"id":"\(id.uuidString)","kind":"apps","size":"small","rows":9}]
            """
        let read = PanelLayout.decode(Data(saved.utf8))
        XCTAssertEqual(read.modules.map(\.kind), [.apps], "A kind of a later version is left out")
        XCTAssertEqual(read.modules[0].id, id)
        XCTAssertEqual(read.modules[0].size, .wide)
        XCTAssertEqual(read.modules[0].rowCount, 4)
        XCTAssertEqual(PanelLayout.decode(Data("[]".utf8)).modules, [], "An empty panel is a choice")
    }

    func testPresetsAreValid() {
        for p in PanelLayout.Preset.allCases {
            let layout = PanelLayout.preset(p)
            XCTAssertFalse(layout.modules.isEmpty)
            for m in layout.modules {
                XCTAssertTrue(m.kind.sizes.contains(m.size))
                XCTAssertTrue(m.kind.isRepeatable || layout.modules.filter { $0.kind == m.kind }.count == 1)
            }
        }
    }
}
