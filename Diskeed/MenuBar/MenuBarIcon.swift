import AppKit
import DiskeedCore
import SwiftUI

/// What the menu bar item shows next to its symbol.
enum MenuBarContent: Equatable {
    case icon
    case disk(read: Double, write: Double)
    case transfer(fraction: Double, rate: Double, paused: Bool)
}

/// The menu bar only takes an image or plain text. This draws a template image of fixed width, so changing numbers do not push neighboring items.
enum MenuBarIcon {
    private static let height: CGFloat = 22, symbol: CGFloat = 16, gap: CGFloat = 5
    // Fonts never change after creation, and the drawing handler may run off the main thread.
    nonisolated(unsafe) private static let number = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
    nonisolated(unsafe) private static let label = NSFont.systemFont(ofSize: 8, weight: .medium)
    private static func width(_ s: String, _ f: NSFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: f]).width) }
    /// Reserves room for the widest possible content. Both displays have the same width.
    private static let readLabel = String(localized: "R", comment: "Read, as short as possible")
    private static let writeLabel = String(localized: "W", comment: "Write, as short as possible")
    private static let labelWidth = max(width(readLabel, label), width(writeLabel, label)) + 3
    private static let textWidth = labelWidth + ["888 MB/s", "88.8 GB/s"].map { width($0, number) }.max()!

    /// Always at least MB/s, so the unit does not flip between KB and MB.
    static func rate(_ v: Double) -> String {
        let m = max(0, v) / 1e6
        if m >= 999.5 { return String(format: "%.1f GB/s", m / 1000) }
        return m < 0.05 ? "0 MB/s" : String(format: m < 9.95 ? "%.1f MB/s" : "%.0f MB/s", m)
    }

    /// wide: system throughput is shown as well, so a transfer takes the same width and nothing moves on a switch.
    static func image(_ c: MenuBarContent, wide: Bool = false) -> NSImage {
        let w: CGFloat =
            switch c {
            case .icon: symbol + 2
            case .disk: symbol + gap + textWidth
            case .transfer: symbol + gap + textWidth - (wide ? 0 : labelWidth)
            }
        let img = NSImage(size: NSSize(width: w, height: height), flipped: false) { _ in
            switch c {
            case .icon: gauge()
            case .disk(let r, let w):
                gauge(); line(readLabel, rate(r), top: true); line(writeLabel, rate(w), top: false)
            case .transfer(let f, let r, let paused):
                ring(f, paused: paused)
                line(nil, "\(Int(min(1, max(0, f)) * 100))%", top: true);
                line(nil, paused ? String(localized: "Paused") : rate(r), top: false)
            }
            return true
        }
        img.isTemplate = true
        return img
    }

    /// The logo fills the 16 pt square in the middle of the bar.
    private static func gauge() {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.addPath(LogoGlyph.path(in: CGRect(x: 1, y: (height - symbol) / 2, width: symbol, height: symbol)))
        c.setFillColor(.black)
        c.fillPath()
    }
    private static func ring(_ f: Double, paused: Bool) {
        let c = NSPoint(x: 1 + symbol / 2, y: height / 2), r = symbol / 2 - 1.25
        func arc(_ to: Double, _ alpha: CGFloat) {
            let p = NSBezierPath()
            p.appendArc(withCenter: c, radius: r, startAngle: 90, endAngle: 90 - 360 * to, clockwise: true)
            p.lineWidth = 2.5; p.lineCapStyle = to < 1 ? .round : .butt
            NSColor.black.withAlphaComponent(alpha).setStroke(); p.stroke()
        }
        arc(0.9999, 0.28)
        if f > 0.005 { arc(min(0.9999, f), 1) }
        if paused {
            NSColor.black.setFill()
            for x in [-2.5, 1.0] { NSRect(x: c.x + x, y: c.y - 2.5, width: 1.5, height: 5).fill() }
        }
    }
    private static func line(_ name: String?, _ value: String, top: Bool) {
        let y: CGFloat = top ? 11 : 0.5, left = symbol + gap
        func draw(_ s: String, _ f: NSFont, _ x: CGFloat, _ alpha: CGFloat) {
            (s as NSString).draw(
                at: NSPoint(x: x, y: y), withAttributes: [.font: f, .foregroundColor: NSColor.black.withAlphaComponent(alpha)])
        }
        guard let name else { return draw(value, number, left, 1) }
        draw(name, label, left, 0.75)
        draw(value, number, left + textWidth - width(value, number), 1)
    }
}

struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingKey.menuBarDisk) private var showDisk = false
    @AppStorage(SettingKey.menuBarTransfer) private var showTransfer = true
    var body: some View {
        let c = content
        Image(nsImage: MenuBarIcon.image(c, wide: showDisk)).accessibilityLabel(text(c))
    }
    private var content: MenuBarContent {
        if showTransfer {
            if let s = model.transfer.status, s.isActive {
                return .transfer(fraction: model.transfer.fraction, rate: s.rate, paused: s.paused)
            }
            if let r = model.finder.current { return .transfer(fraction: r.fraction, rate: r.copy.rate, paused: false) }
        }
        guard showDisk else { return .icon }
        // The average of the last three seconds keeps the numbers from jumping.
        let near = model.totalHistory.suffix(3), n = Double(max(1, near.count))
        return .disk(read: near.reduce(0) { $0 + $1.read } / n, write: near.reduce(0) { $0 + $1.write } / n)
    }
    private func text(_ c: MenuBarContent) -> String {
        switch c {
        case .icon: "Diskeed"
        case .disk(let r, let w): String(localized: "Diskeed, reading \(MenuBarIcon.rate(r)), writing \(MenuBarIcon.rate(w))")
        case .transfer(let f, let r, let p):
            String(localized: "Diskeed, transfer \(Fmt.percent(f)), \(p ? String(localized: "Paused") : MenuBarIcon.rate(r))")
        }
    }
}
