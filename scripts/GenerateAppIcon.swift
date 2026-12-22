import AppKit
import Foundation

// Use the same system vector symbol as the menu bar rather than approximating it.
func renderIcon(size: Int) throws -> Data {
    let side = CGFloat(size)
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw NSError(domain: "AppIcon", code: 1)
    }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    context.cgContext.clear(NSRect(x: 0, y: 0, width: side, height: side))

    let background = NSBezierPath(roundedRect: NSRect(x: side * 0.10, y: side * 0.10, width: side * 0.80, height: side * 0.80),
                                  xRadius: side * 0.18, yRadius: side * 0.18)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    shadow.shadowBlurRadius = side * 0.025
    shadow.shadowOffset = NSSize(width: 0, height: -side * 0.012)
    shadow.set()
    NSColor(calibratedRed: 0.10, green: 0.25, blue: 0.78, alpha: 1).setFill()
    background.fill()
    NSGraphicsContext.restoreGraphicsState()

    let gradient = NSGradient(starting: NSColor(calibratedRed: 0.02, green: 0.64, blue: 0.98, alpha: 1),
                              ending: NSColor(calibratedRed: 0.19, green: 0.14, blue: 0.64, alpha: 1))!
    gradient.draw(in: background, angle: -65)
    NSColor.white.withAlphaComponent(0.20).setStroke()
    background.lineWidth = max(0.5, side / 1024)
    background.stroke()

    let configuration = NSImage.SymbolConfiguration(pointSize: side * 0.50, weight: .medium)
        .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
    guard let waveform = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else {
        throw NSError(domain: "AppIcon", code: 2)
    }
    let scale = min(side * 0.53 / waveform.size.width, side * 0.50 / waveform.size.height)
    let width = waveform.size.width * scale
    let height = waveform.size.height * scale
    waveform.draw(in: NSRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height),
                  from: .zero, operation: .sourceOver, fraction: 1)
    context.flushGraphics()
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw NSError(domain: "AppIcon", code: 3) }
    return png
}

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
        let name = "icon_\(points)x\(points)" + (density == 2 ? "@2x" : "") + ".png"
        try renderIcon(size: points * density).write(to: output.appendingPathComponent(name))
    }
}
