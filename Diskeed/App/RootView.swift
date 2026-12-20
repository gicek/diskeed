import DiskeedCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { model.page }, set: { if let p = $0 { model.page = p } })) {
                Section {
                    ForEach(AppSection.allCases) { s in
                        Label(s.title, systemImage: s.symbol).badge(badge(s)).tag(AppPage.section(s))
                    }
                }
                Section("Disks") {
                    ForEach(model.volumes) { VolumeSidebarRow(volume: $0).tag(AppPage.volume($0.id)) }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            switch model.page {
            case .section(.overview): OverviewView()
            case .section(.transfer): TransferView()
            case .section(.space): SpaceView()
            case .section(.benchmark): BenchmarkView()
            case .section(.ports): PortsView()
            case .volume(let id):
                if let v = model.volumes.first(where: { $0.id == id }) { VolumeView(volume: v).id(id) } else { ProgressView() }
            }
        }
    }

    private func badge(_ s: AppSection) -> Text? {
        switch s {
        case .transfer where model.transfer.isRunning:
            Text(Fmt.percent(model.transfer.fraction))
        case .transfer: model.finder.current.map { Text(Fmt.percent($0.fraction)) }
        case .space where model.space.isScanning: Text("Scanning")
        case .benchmark where model.bench.isRunning: Text("Testing")
        default: nil
        }
    }
}

private struct VolumeSidebarRow: View {
    @Environment(AppModel.self) private var model
    let volume: VolumeInfo
    var body: some View {
        HStack {
            Label(volume.name, systemImage: volumeSymbol(volume)).lineLimit(1)
            Spacer(minLength: 4)
            if volume.canEject {
                Button {
                    model.eject(volume)
                } label: {
                    Image(systemName: "eject.fill").font(.caption)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Eject “\(volume.name)”").accessibilityLabel("Eject “\(volume.name)”")
            }
        }
        .contextMenu { VolumeActions(volume: volume) }
    }
}
