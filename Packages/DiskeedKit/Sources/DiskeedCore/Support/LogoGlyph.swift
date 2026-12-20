import CoreGraphics
import Foundation

/// The one-color logo for the menu bar and the Finder menu: a disk with the gauge cut out.
/// It matches `design/logo/diskeed-logo-1024-menubar.svg`. Coordinates are those of Core Graphics, with y pointing up.
public enum LogoGlyph {
    /// Radii as fractions of the disk radius, and angles in degrees, counterclockwise from the right.
    static let gaugeOuter = 0.8, gaugeInner = 0.5875, hub = 0.1625, needleWidth = 0.15, needleTip = 0.40625
    static let arcStart = 225.0, arcEnd = -45.0, needle = 42.0

    /// The filled shape inside the largest circle that fits in `rect`.
    public static func path(in rect: CGRect) -> CGPath {
        let r = min(rect.width, rect.height) / 2, c = CGPoint(x: rect.midX, y: rect.midY)
        func point(_ radius: Double, _ degrees: Double) -> CGPoint {
            let a = degrees * .pi / 180
            return CGPoint(x: c.x + r * radius * cos(a), y: c.y + r * radius * sin(a))
        }
        let slot = CGMutablePath()
        slot.addArc(
            center: c, radius: r * (gaugeOuter + gaugeInner) / 2, startAngle: arcStart * .pi / 180,
            endAngle: arcEnd * .pi / 180, clockwise: true)
        let arm = CGMutablePath()
        arm.move(to: c)
        arm.addLine(to: point(needleTip, needle))
        let cut = slot.copy(strokingWithWidth: r * (gaugeOuter - gaugeInner), lineCap: .round, lineJoin: .round, miterLimit: 1)
            .union(arm.copy(strokingWithWidth: r * needleWidth, lineCap: .round, lineJoin: .round, miterLimit: 1))
            .union(CGPath(ellipseIn: CGRect(x: c.x - r * hub, y: c.y - r * hub, width: 2 * r * hub, height: 2 * r * hub), transform: nil))
        let disk = CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r), transform: nil)
        return disk.subtracting(cut)
    }
}
