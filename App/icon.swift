// Draws the app icon: a white air purifier with clean air rising from it.
// Usage: icon <folder.iconset>
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func ellipse(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ fill: NSColor) {
    fill.setFill()
    NSBezierPath(ovalIn: NSRect(x: x - rx, y: y - ry, width: 2 * rx, height: 2 * ry)).fill()
}

/// Drawn on a 1024-point square, with y going up.
func draw(pixels: Int) {
    let scale = NSAffineTransform()
    scale.scale(by: CGFloat(pixels) / 1024)
    scale.concat()
    let small = pixels <= 32 // too few pixels for the vent holes, and thin lines would vanish

    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: color(0x9BD3FF), ending: color(0x3C7BE6))!.draw(in: tile, angle: -90)

    ellipse(512, 232, 210, 30, color(0x1C3F8A, 0.3)) // shadow
    ellipse(512, 284, 180, 58, .white) // body
    NSRect(x: 332, y: 284, width: 360, height: 310).fill()
    ellipse(512, 594, 180, 58, color(0xDBE8FB)) // top
    ellipse(512, 594, 104, 31, color(0x3C7BE6))
    if !small {
        for row in 0..<4 { for column in 0..<7 { ellipse(400 + CGFloat(column) * 37.3, 396 - CGFloat(row) * 40, 9, 9, color(0x9DB6DE)) } }
    }

    NSColor.white.setStroke()
    for (x, y, height) in [(420, 694, 94), (512, 708, 110), (604, 694, 94)] as [(CGFloat, CGFloat, CGFloat)] {
        let air = NSBezierPath()
        air.move(to: NSPoint(x: x, y: y))
        let bend = NSPoint(x: x - 30, y: y + height / 2 + 3), end = NSPoint(x: x + 10, y: y + height)
        air.curve(to: end, controlPoint1: NSPoint(x: x + (bend.x - x) * 2 / 3, y: y + (bend.y - y) * 2 / 3),
                  controlPoint2: NSPoint(x: end.x + (bend.x - end.x) * 2 / 3, y: end.y + (bend.y - end.y) * 2 / 3))
        air.lineWidth = small ? 42 : 26
        air.lineCapStyle = .round
        air.stroke()
    }
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(pixels: pixels)
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try! rep.representation(using: .png, properties: [:])!.write(to: folder.appending(path: name))
    }
}
