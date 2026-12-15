// Builds the app icon from the full-bleed logo. Run it with `make icon`.
// Usage: swift scripts/make_icon.swift <1024 px square PNG> <output .icns>
import AppKit

let source = CommandLine.arguments[1]
let out = CommandLine.arguments[2]
guard let art = NSImage(contentsOfFile: source) else {
    FileHandle.standardError.write(Data("error: cannot read \(source)\n".utf8))
    exit(1)
}
let set = NSTemporaryDirectory() + "Diskeed-\(UUID().uuidString).iconset"
try FileManager.default.createDirectory(atPath: set, withIntermediateDirectories: true)

// The macOS icon grid: an 824 pt rounded square in a 1024 pt canvas, with a soft shadow below.
func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    context.imageInterpolation = .high
    NSGraphicsContext.current = context
    let c = context.cgContext
    let scale = CGFloat(px) / 1024
    c.scaleBy(x: scale, y: scale)
    let rect = NSRect(x: 100, y: 100, width: 824, height: 824)
    let body = NSBezierPath(roundedRect: rect, xRadius: 186, yRadius: 186)

    c.saveGState()
    c.setShadow(
        offset: CGSize(width: 0, height: -10 * scale), blur: 24 * scale,
        color: NSColor.black.withAlphaComponent(0.3).cgColor)
    NSColor.black.setFill()
    body.fill()
    c.restoreGState()

    body.addClip()
    art.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for s in [16, 32, 128, 256, 512] {
    try draw(s).write(to: URL(fileURLWithPath: "\(set)/icon_\(s)x\(s).png"))
    try draw(s * 2).write(to: URL(fileURLWithPath: "\(set)/icon_\(s)x\(s)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set, "-o", out]
try p.run()
p.waitUntilExit()
try? FileManager.default.removeItem(atPath: set)
exit(p.terminationStatus)
