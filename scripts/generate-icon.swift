import AppKit
import Foundation

let output = CommandLine.arguments.dropFirst().first ?? ".build-cache/AppIcon.iconset"
try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
for size in [16, 32, 64, 128, 256, 512, 1024] {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    let shape = NSBezierPath(roundedRect: NSRect(x: 64, y: 64, width: 896, height: 896), xRadius: 200, yRadius: 200)
    NSGradient(starting: NSColor(calibratedRed: 0.08, green: 0.16, blue: 0.26, alpha: 1), ending: NSColor(calibratedRed: 0.025, green: 0.055, blue: 0.12, alpha: 1))!.draw(in: shape, angle: -90)
    NSColor(calibratedRed: 0.15, green: 0.85, blue: 0.92, alpha: 1).setStroke()
    let brackets = NSBezierPath(); brackets.lineWidth = 62; brackets.lineCapStyle = .round; brackets.lineJoinStyle = .round
    for (x,y,sx,sy) in [(280.0,744.0,1.0,-1.0), (744.0,744.0,-1.0,-1.0), (280.0,280.0,1.0,1.0), (744.0,280.0,-1.0,1.0)] {
        brackets.move(to: NSPoint(x:x + sx * 125,y:y)); brackets.line(to:NSPoint(x:x,y:y)); brackets.line(to:NSPoint(x:x,y:y + sy * 125))
    }
    brackets.stroke()
    NSColor.white.withAlphaComponent(0.95).setStroke(); let circle = NSBezierPath(ovalIn: NSRect(x: 420, y: 420, width: 184, height: 184)); circle.lineWidth = 38; circle.stroke()
    NSColor.systemOrange.setFill(); NSBezierPath(ovalIn: NSRect(x: 712, y: 710, width: 102, height: 102)).fill()
    NSGraphicsContext.restoreGraphicsState()
    let data = bitmap.representation(using: .png, properties: [:])!
    if size <= 512 { try data.write(to: URL(fileURLWithPath: output).appendingPathComponent("icon_\(size)x\(size).png")) }
    if size >= 32 { try data.write(to: URL(fileURLWithPath: output).appendingPathComponent("icon_\(size/2)x\(size/2)@2x.png")) }
}
