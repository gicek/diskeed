import DiskeedCore
import SwiftUI

let finderIcon = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")

/// Compact progress for the overview, the disk pages and the menu bar.
struct FinderCopyRow: View {
    let record: FinderRecord
    var body: some View {
        let c = record.copy
        HStack(spacing: 12) {
            Image(nsImage: finderIcon).resizable().frame(width: 32, height: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(c.title).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 12)
                    Text(c.isPreparing ? String(localized: "Preparing") : Fmt.rate(c.rate)).font(.callout.weight(.medium)).monospacedDigit()
                        .fixedSize()
                }
                Meter(fraction: record.fraction, height: 6)
                HStack {
                    Text(record.route).lineLimit(1)
                    Spacer(minLength: 12)
                    Text(progress(c)).monospacedDigit().fixedSize()
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
    private func progress(_ c: FinderCopy) -> String {
        guard !c.isPreparing else { return "" }
        let p = Fmt.percent(record.fraction)
        return c.remaining(record.estimate).map { Fmt.list([p, String(localized: "about \(Fmt.duration($0)) left")]) } ?? p
    }
}

/// The running copies on the overview and the disk pages. A click opens the analysis.
struct ActiveFinderCopies: View {
    @Environment(AppModel.self) private var model
    let records: [FinderRecord]
    var body: some View {
        if !records.isEmpty {
            PageSection("Copying in Finder") {
                ForEach(records) { r in
                    Button {
                        model.showTransfer(.finder)
                    } label: {
                        Card { FinderCopyRow(record: r) }.contentShape(.rect(cornerRadius: 18))
                    }
                    .buttonStyle(.plain).help("Show the analysis")
                }
            }
        }
    }
}
