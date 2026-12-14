// Draws Freefall's app icon and writes Resources/AppIcon.icns.
// Run from the repo root:  swift scripts/make-icon.swift
import AppKit

let canvas: CGFloat = 1024
// macOS icon grid: the tile is 824 pt inside a 1024 pt canvas.
let tileRect = NSRect(x: 100, y: 100, width: 824, height: 824)

func drawIcon(size: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: canvas, height: canvas)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let context = NSGraphicsContext.current!.cgContext

    // Drop shadow under the tile.
    let tile = NSBezierPath(roundedRect: tileRect, xRadius: 185, yRadius: 185)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -14), blur: 36,
                      color: NSColor.black.withAlphaComponent(0.35).cgColor)
    NSColor.black.setFill()
    tile.fill()
    context.restoreGState()

    // Indigo → violet → pink gradient tile.
    context.saveGState()
    tile.addClip()
    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.27, green: 0.31, blue: 0.95, alpha: 1),
        NSColor(calibratedRed: 0.55, green: 0.27, blue: 0.93, alpha: 1),
        NSColor(calibratedRed: 0.93, green: 0.36, blue: 0.70, alpha: 1),
    ])!
    gradient.draw(in: tileRect, angle: -60)

    // Soft highlight across the top.
    let glow = NSGradient(colors: [NSColor.white.withAlphaComponent(0.28), NSColor.white.withAlphaComponent(0)])!
    glow.draw(in: NSRect(x: tileRect.minX, y: tileRect.midY, width: tileRect.width, height: tileRect.height / 2), angle: -90)
    context.restoreGState()

    // White waveform glyph.
    let config = NSImage.SymbolConfiguration(pointSize: 430, weight: .semibold)
    if let symbol = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)?
        .withSymbolConfiguration(config) {
        let tinted = NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect)
            NSColor.white.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        let s = tinted.size
        let origin = NSPoint(x: tileRect.midX - s.width / 2, y: tileRect.midY - s.height / 2)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -8), blur: 20,
                          color: NSColor.black.withAlphaComponent(0.25).cgColor)
        tinted.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
        context.restoreGState()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = base * scale
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let data = drawIcon(size: pixels).representation(using: .png, properties: [:])!
        try data.write(to: iconset.appendingPathComponent(name))
    }
}

let output = URL(fileURLWithPath: "Resources/AppIcon.icns")
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try task.run()
task.waitUntilExit()
guard task.terminationStatus == 0 else { fatalError("iconutil failed") }
try? fm.removeItem(at: iconset)
print("Wrote \(output.path)")
