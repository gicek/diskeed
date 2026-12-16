import DiskeedCore
import SwiftUI

extension Color {
    init(light: UInt32, dark: UInt32) {
        func c(_ h: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1)
        }
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? c(dark) : c(light) })
    }
    // Reads are blue and writes are orange throughout the app. Both pass a color vision deficiency check.
    static let read = Color(light: 0x257DE0, dark: 0x338CED)
    static let write = Color(light: 0xF47230, dark: 0xE76624)
    static let cardFill = Color.primary.opacity(0.045)
    /// Folder colors of the Space page, in a fixed order. Every tile also has a text label.
    static let categorical: [Color] = [
        Color(light: 0x257DE0, dark: 0x338CED), Color(light: 0xF47230, dark: 0xE76624), Color(light: 0x00B894, dark: 0x00A888),
        Color(light: 0xF2A600, dark: 0xD28E05), Color(light: 0xEE7FAC, dark: 0xE24D8B), Color(light: 0x008A17, dark: 0x0AAC23),
        Color(light: 0x6A4CE2, dark: 0x9887EF),
    ]
}

/// A group in the content layer, like the groups in System Settings. Glass is reserved for navigation.
struct Card<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.cardFill, in: .rect(cornerRadius: 18, style: .continuous))
    }
}

struct Page<Content: View>: View {
    var maxWidth: CGFloat = 1040
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) { content }
                .padding(.horizontal, 28).padding(.top, 12).padding(.bottom, 32)
                .frame(maxWidth: maxWidth, alignment: .leading).frame(maxWidth: .infinity)
        }
        .softTopEdge()
    }
}

/// A section with its title above the content.
struct PageSection<Content: View>: View {
    let title: LocalizedStringKey; var detail: String?
    @ViewBuilder var content: Content
    init(_ title: LocalizedStringKey, detail: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.detail = detail; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title3.weight(.semibold))
                Spacer()
                if let detail { Text(detail).font(.callout).foregroundStyle(.secondary).monospacedDigit() }
            }
            .padding(.horizontal, 4)
            content
        }
    }
}

/// Rows with a label on the left and a value on the right.
struct InfoList: View {
    let rows: [(LocalizedStringKey, String)]
    var body: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                    if i > 0 { Divider().padding(.horizontal, 18) }
                    HStack(alignment: .firstTextBaseline, spacing: 20) {
                        Text(r.0).fixedSize()
                        Spacer(minLength: 0)
                        Text(r.1).foregroundStyle(.secondary).monospacedDigit().multilineTextAlignment(.trailing).textSelection(.enabled)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

struct FindingList: View {
    let findings: [Finding]
    var body: some View {
        // By position: two disks with the same name can have the same finding.
        Card {
            VStack(alignment: .leading, spacing: 14) { ForEach(Array(findings.enumerated()), id: \.offset) { FindingRow(finding: $1) } }
        }
    }
}

struct FindingRow: View {
    let finding: Finding
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon.0).foregroundStyle(icon.1).font(.body).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(finding.title).font(.callout.weight(.medium))
                Text(finding.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(
                    .enabled)
            }
        }
        .accessibilityElement(children: .combine)
    }
    private var icon: (String, Color) {
        switch finding.level {
        case .good: ("checkmark.circle.fill", .green)
        case .info: ("info.circle.fill", .secondary)
        case .warning: ("exclamationmark.triangle.fill", .orange)
        case .critical: ("xmark.octagon.fill", .red)
        }
    }
}
