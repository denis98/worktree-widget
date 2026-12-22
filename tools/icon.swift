// Draws Resources/AppIcon.icns: swift tools/icon.swift
import AppKit

func draw(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let scale = CGFloat(pixels) / 1024
    NSAffineTransform(transform: AffineTransform(scale: scale)).concat()

    // Apple's grid: an 824 point tile in a 1024 point canvas.
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(red: 0.12, green: 0.62, blue: 0.55, alpha: 1), ending: NSColor(red: 0.20, green: 0.22, blue: 0.58, alpha: 1))!
        .draw(in: tile, angle: -70)

    // A trunk with three branches, each ending in a worktree with its state.
    let lines = NSBezierPath()
    lines.lineWidth = 46
    lines.lineCapStyle = .round
    lines.move(to: NSPoint(x: 512, y: 215)); lines.line(to: NSPoint(x: 512, y: 700))
    lines.move(to: NSPoint(x: 512, y: 330))
    lines.curve(to: NSPoint(x: 300, y: 590), controlPoint1: NSPoint(x: 512, y: 460), controlPoint2: NSPoint(x: 300, y: 430))
    lines.move(to: NSPoint(x: 512, y: 330))
    lines.curve(to: NSPoint(x: 724, y: 590), controlPoint1: NSPoint(x: 512, y: 460), controlPoint2: NSPoint(x: 724, y: 430))
    NSColor.white.setStroke()
    lines.stroke()
    for (x, y, color) in [(300, 610, NSColor.systemOrange), (512, 730, .systemGreen), (724, 610, .systemBlue)] as [(CGFloat, CGFloat, NSColor)] {
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: x - 98, y: y - 98, width: 196, height: 196)).fill()
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: x - 66, y: y - 66, width: 132, height: 132)).fill()
    }
    return bitmap.representation(using: .png, properties: [:])!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let iconutil = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"])
iconutil.waitUntilExit()
exit(iconutil.terminationStatus)
