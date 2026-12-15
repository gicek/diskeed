import DiskeedCore
import SwiftUI

struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let s = model.transfer.status, s.isActive {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(s.paused ? String(localized: "Paused") : s.phase.title).font(.headline); Spacer();
                        Text(Fmt.rate(s.rate)).monospacedDigit()
                    }
                    ProgressView(value: model.transfer.fraction)
                }
                Divider()
            }
            if !model.finder.active.isEmpty {
                ForEach(model.finder.active) { FinderCopyRow(record: $0) }
                Divider()
            }
            ForEach(model.volumes) { v in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(v.name, systemImage: volumeSymbol(v)).font(.callout.weight(.medium)).lineLimit(1)
                        Spacer()
                        Text("\(Fmt.bytes(v.available)) available").font(.callout).foregroundStyle(
                            v.usedFraction > 0.9 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)
                        ).monospacedDigit()
                    }
                    StorageBar(volume: v, height: 7)
                    if v.kind != .network { RateLine(rate: model.rate(v) ?? DiskRate(), column: 110) }
                }
            }
            Divider()
            ProcessList(rows: 4, spacing: 8, column: 92)
            Divider()
            HStack {
                Button("Open Diskeed") {
                    openWindow(id: "main"); NSApp.activate()
                }.buttonStyle(.glass)
                Spacer()
                SettingsLink { Image(systemName: "gearshape") }.help("Settings").accessibilityLabel("Settings")
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Image(systemName: "power")
                }.help("Quit Diskeed").accessibilityLabel("Quit Diskeed")
            }
        }
        .buttonStyle(.borderless).padding(16).frame(width: 380)
    }
}
