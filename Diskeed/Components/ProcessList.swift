import DiskeedCore
import SwiftUI

/// A process list of fixed height. Apps appear and disappear in place, so the panel keeps its size.
struct ProcessList: View {
    @Environment(AppModel.self) private var model
    let rows: Int, spacing: CGFloat; var column: CGFloat = 108
    var body: some View {
        let list = Array(model.processes.prefix(rows))
        VStack(spacing: spacing) {
            ForEach(list) { ProcessRow(process: $0, column: column).frame(height: 18).geometryGroup().transition(.opacity) }
        }
        .frame(maxWidth: .infinity, minHeight: CGFloat(rows) * 18 + CGFloat(rows - 1) * spacing, alignment: .top)
        .overlay {
            if list.isEmpty { Label("No notable disk activity", systemImage: "moon.zzz").font(.callout).foregroundStyle(.secondary) }
        }
        .animation(.smooth(duration: 0.3), value: list.map(\.id))
    }
}

struct ProcessRow: View {
    let process: ProcessRate; var column: CGFloat = 108
    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: icon).resizable().frame(width: 18, height: 18)
            Text(name).font(.callout).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            RateLine(rate: DiskRate(read: process.read, write: process.write), column: column)
        }
        .help(process.path)
    }
    private var name: String {
        guard let a = process.appPath else { return process.name }
        let n = FileManager.default.displayName(atPath: a)
        return n.hasSuffix(".app") ? String(n.dropLast(4)) : n
    }
    private var icon: NSImage { NSWorkspace.shared.icon(forFile: process.appPath ?? (process.path.isEmpty ? "/bin/ls" : process.path)) }
}
