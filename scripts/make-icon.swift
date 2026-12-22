import AppKit

// Draws the app icon: a sheet of steno paper with its ruling, the red margin rule and
// Utter's three-bar mark in ink. Usage: swift make-icon.swift <output.iconset>
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func draw(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024
    let sheet = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let shape = NSBezierPath(roundedRect: sheet, xRadius: 186 * s, yRadius: 186 * s)

    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color(0x1B2335, 0.28)
    shadow.shadowBlurRadius = 24 * s
    shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
    shadow.set()
    color(0xEFF2E6).setFill()
    shape.fill()
    NSGraphicsContext.current?.restoreGraphicsState()

    NSGraphicsContext.current?.saveGraphicsState()
    shape.addClip()
    NSGradient(starting: color(0xF5F7EE), ending: color(0xE1E8D2))?.draw(in: sheet, angle: -90)
    color(0xC9D3B8).setFill()
    var y = sheet.minY + 132 * s
    while y < sheet.maxY - 60 * s {
        NSRect(x: sheet.minX, y: y, width: sheet.width, height: max(1, 5 * s)).fill()
        y += 104 * s
    }
    color(0xC23B4E, 0.85).setFill()
    NSRect(x: sheet.minX + 238 * s, y: sheet.minY, width: max(1, 9 * s), height: sheet.height).fill()
    NSGraphicsContext.current?.restoreGraphicsState()

    color(0x1B2335).setFill()
    let heights: [CGFloat] = [250, 430, 250]
    let width: CGFloat = 92 * s, gap: CGFloat = 64 * s
    var x = sheet.midX + 72 * s - (width * 3 + gap * 2) / 2
    for h in heights {
        let bar = NSRect(x: x, y: sheet.midY - h * s / 2, width: width, height: h * s)
        NSBezierPath(roundedRect: bar, xRadius: width / 2, yRadius: width / 2).fill()
        x += width + gap
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    let data = draw(size: CGFloat(px)).representation(using: .png, properties: [:])!
    try! data.write(to: out.appendingPathComponent("icon_\(name).png"))
}
