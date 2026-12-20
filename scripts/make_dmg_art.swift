// Draws the background of the DMG window and the icon of the mounted volume. Run it with `make dmg-art`.
// Usage: swift scripts/make_dmg_art.swift <app icon .icns> <output folder>
//
// Finder draws the app and the Applications folder on top of the background, at the positions in
// scripts/dmg_settings.py. They must match `Layout`.
import AppKit

enum Layout {
    static let size = CGSize(width: 700, height: 400)
    static let iconSize: CGFloat = 128
    // From the top left, as in dmg_settings.py.
    static let app = CGPoint(x: 170, y: 190)
    static let applications = CGPoint(x: 510, y: 190)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func bitmap(_ width: Int, _ height: Int) -> NSBitmapImageRep {
    NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
}

func draw(into rep: NSBitmapImageRep, _ body: (CGContext) -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    context.imageInterpolation = .high
    NSGraphicsContext.current = context
    body(context.cgContext)
    NSGraphicsContext.restoreGraphicsState()
}

func write(_ rep: NSBitmapImageRep, to path: String) {
    guard let data = rep.representation(using: .png, properties: [:]) else { fail("cannot encode \(path)") }
    do { try data.write(to: URL(fileURLWithPath: path)) } catch { fail("cannot write \(path)") }
}

// MARK: Background

/// A light backdrop with the path of the drag: dots that grow stronger, then a chevron.
func background(scale: CGFloat) -> NSBitmapImageRep {
    let rep = bitmap(Int(Layout.size.width * scale), Int(Layout.size.height * scale))
    // The size in points lets dmgbuild pair the two files.
    rep.size = Layout.size
    draw(into: rep) { c in
        let space = CGColorSpaceCreateDeviceRGB()
        func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
            CGColor(colorSpace: space, components: [r, g, b, a])!
        }
        // Drawing coordinates start at the bottom left.
        func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: Layout.size.height - p.y) }

        let base = CGGradient(
            colorsSpace: space, colors: [color(0.965, 0.972, 0.99), color(0.9, 0.925, 0.97)] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(base, start: CGPoint(x: 0, y: Layout.size.height), end: .zero, options: [])
        for (center, tint, radius) in [
            (Layout.applications, color(0.35, 0.34, 0.84, 0.14), 280.0), (Layout.app, color(0.15, 0.49, 0.88, 0.12), 220.0),
        ] {
            let glow = CGGradient(colorsSpace: space, colors: [tint, tint.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
            c.drawRadialGradient(glow, startCenter: point(center), startRadius: 0, endCenter: point(center), endRadius: radius, options: [])
        }

        let y = Layout.size.height - Layout.app.y
        let start = Layout.app.x + Layout.iconSize / 2 + 26, end = Layout.applications.x - Layout.iconSize / 2 - 30
        let count = 6
        for i in 0..<count {
            let progress = CGFloat(i) / CGFloat(count - 1)
            c.setFillColor(color(0.145, 0.49, 0.88, 0.2 + 0.7 * progress))
            c.fillEllipse(in: CGRect(x: start + (end - start - 16) * progress - 4, y: y - 4, width: 8, height: 8))
        }
        c.setStrokeColor(color(0.145, 0.49, 0.88))
        c.setLineWidth(2.5)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        c.move(to: CGPoint(x: end - 4, y: y + 10))
        c.addLine(to: CGPoint(x: end + 6, y: y))
        c.addLine(to: CGPoint(x: end - 4, y: y - 10))
        c.strokePath()
    }
    return rep
}

// MARK: Volume icon

/// The removable disk of macOS, which a mounted DMG shows by default, with the app icon in place of its arrow.
func volumeIcon(appIcon: NSImage) -> NSBitmapImageRep {
    let diskPath = "/System/Library/Extensions/IOStorageFamily.kext/Contents/Resources/Removable.icns"
    guard let disk = NSImage(contentsOfFile: diskPath) else { fail("cannot read \(diskPath)") }
    let size = 1024
    // The arrow on the face of the disk, in pixels from the top left.
    let arrow = (minX: 330, maxX: 694, minY: 262, maxY: 660)
    let rep = bitmap(size, size)
    draw(into: rep) { _ in disk.draw(in: NSRect(x: 0, y: 0, width: size, height: size)) }

    // Fills each row of the arrow's box from the clean pixels on both sides. The face has only a faint horizontal
    // gradient. This works on the bytes, because a conversion between color spaces would leave a visible box.
    if let data = rep.bitmapData {
        let pixelBytes = rep.bitsPerPixel / 8, span = Double(arrow.maxX - arrow.minX)
        for y in arrow.minY..<arrow.maxY {
            let row = data + y * rep.bytesPerRow
            let left = row + arrow.minX * pixelBytes, right = row + arrow.maxX * pixelBytes
            for x in (arrow.minX + 1)..<arrow.maxX {
                let t = Double(x - arrow.minX) / span, pixel = row + x * pixelBytes
                for channel in 0..<pixelBytes {
                    pixel[channel] = UInt8((Double(left[channel]) * (1 - t) + Double(right[channel]) * t).rounded())
                }
            }
        }
    }

    // The app icon already has its margin and shadow, so it is drawn larger than the mark it shows.
    let side: CGFloat = 520, center = CGPoint(x: 512, y: CGFloat(size) - 452)
    draw(into: rep) { _ in
        appIcon.draw(in: NSRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side))
    }
    return rep
}

func writeICNS(_ rep: NSBitmapImageRep, to path: String) {
    let set = NSTemporaryDirectory() + "Diskeed-volume-\(UUID().uuidString).iconset"
    do { try FileManager.default.createDirectory(atPath: set, withIntermediateDirectories: true) } catch { fail("cannot create \(set)") }
    defer { try? FileManager.default.removeItem(atPath: set) }
    for base in [16, 32, 128, 256, 512] {
        for (factor, suffix) in [(1, ""), (2, "@2x")] {
            let pixels = base * factor, small = bitmap(pixels, pixels)
            draw(into: small) { _ in rep.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels)) }
            write(small, to: "\(set)/icon_\(base)x\(base)\(suffix).png")
        }
    }
    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["-c", "icns", set, "-o", path]
    do { try iconutil.run() } catch { fail("cannot run iconutil") }
    iconutil.waitUntilExit()
    if iconutil.terminationStatus != 0 { fail("iconutil failed") }
}

// MARK: Main

guard CommandLine.arguments.count == 3 else { fail("usage: swift scripts/make_dmg_art.swift <app icon .icns> <output folder>") }
let folder = CommandLine.arguments[2]
guard let appIcon = NSImage(contentsOfFile: CommandLine.arguments[1]) else { fail("cannot read \(CommandLine.arguments[1])") }
do { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) } catch { fail("cannot create \(folder)") }

write(background(scale: 1), to: "\(folder)/background.png")
write(background(scale: 2), to: "\(folder)/background@2x.png")
let volume = volumeIcon(appIcon: appIcon)
write(volume, to: "\(folder)/volume.png")
writeICNS(volume, to: "\(folder)/volume.icns")
print("==> \(folder)")
