// Draws the app icon: a white fan on blue. Usage: icon <folder.iconset>
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func draw(_ size: CGFloat) {
    let s = size / 1024
    let body = NSBezierPath(roundedRect: NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s), xRadius: 185 * s, yRadius: 185 * s)
    NSGradient(starting: NSColor(srgbRed: 0.42, green: 0.72, blue: 0.98, alpha: 1),
               ending: NSColor(srgbRed: 0.10, green: 0.39, blue: 0.80, alpha: 1))!.draw(in: body, angle: -90)
    NSColor.white.setFill()
    for i in 0..<4 {
        let blade = NSBezierPath()
        blade.move(to: NSPoint(x: 0, y: 30))
        blade.curve(to: NSPoint(x: 60, y: 300), controlPoint1: NSPoint(x: -150, y: 120), controlPoint2: NSPoint(x: -110, y: 310))
        blade.curve(to: NSPoint(x: 0, y: 30), controlPoint1: NSPoint(x: 210, y: 290), controlPoint2: NSPoint(x: 160, y: 110))
        let t = NSAffineTransform()
        t.scale(by: s)
        t.translateX(by: 512, yBy: 512)
        t.rotate(byDegrees: CGFloat(i) * 90)
        blade.transform(using: t as AffineTransform)
        blade.fill()
    }
    let hub = NSRect(x: 462 * s, y: 462 * s, width: 100 * s, height: 100 * s)
    NSBezierPath(ovalIn: hub).fill()
    NSColor(srgbRed: 0.22, green: 0.53, blue: 0.89, alpha: 1).setFill()
    NSBezierPath(ovalIn: hub.insetBy(dx: 24 * s, dy: 24 * s)).fill()
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = points * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(CGFloat(px))
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try! rep.representation(using: .png, properties: [:])!.write(to: folder.appending(path: name))
    }
}
