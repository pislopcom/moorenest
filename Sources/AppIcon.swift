import AppKit

/// Writes the Finder icon as an .iconset folder, which `iconutil` turns into an .icns file.
func renderAppIcon(to folder: String) throws {
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let side = points * scale
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            drawAppIcon(CGFloat(side))
            NSGraphicsContext.restoreGraphicsState()
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder)
                .appendingPathComponent("icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
        }
    }
}

private func drawAppIcon(_ side: CGFloat) {
    // Apple's icon grid: an 824-point tile on a 1024-point canvas
    let inset = side * 100 / 1024
    let tile = NSRect(x: 0, y: 0, width: side, height: side).insetBy(dx: inset, dy: inset)
    let shape = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)
    NSGradient(starting: NSColor(srgbRed: 0.98, green: 0.62, blue: 0.28, alpha: 1),
               ending: NSColor(srgbRed: 0.80, green: 0.28, blue: 0.16, alpha: 1))!.draw(in: shape, angle: -90)
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: tile.minX + tile.width * x, y: tile.minY + tile.height * y) }
    func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: NSRect(x: p(x - r, 0).x, y: p(0, y - r).y, width: tile.width * r * 2, height: tile.height * r * 2))
    }
    // A mooring buoy: the ring a rope goes through, the float, and the water it sits in
    NSColor.white.set()
    let ring = circle(0.5, 0.76, 0.085)
    ring.lineWidth = tile.width * 0.05
    ring.stroke()
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(rect: NSRect(origin: p(0, 0.33), size: NSSize(width: tile.width, height: tile.height))).addClip()
    circle(0.5, 0.45, 0.235).fill()
    NSGraphicsContext.restoreGraphicsState()
    for (y, x, w) in [(0.255, 0.18, 0.64), (0.165, 0.30, 0.40)] as [(CGFloat, CGFloat, CGFloat)] {
        NSBezierPath(roundedRect: NSRect(origin: p(x, y), size: NSSize(width: tile.width * w, height: tile.height * 0.045)),
                     xRadius: tile.width * 0.0225, yRadius: tile.width * 0.0225).fill()
    }
}
