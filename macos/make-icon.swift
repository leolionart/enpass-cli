// Draws Resources/AppIcon.icns. Run from macos/: swift make-icon.swift
import AppKit

func draw(_ size: CGFloat) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let scale = NSAffineTransform()
    scale.scale(by: size / 1024)
    scale.concat()

    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: NSColor(srgbRed: 0.05, green: 0.17, blue: 0.33, alpha: 1),
               ending: NSColor(srgbRed: 0.10, green: 0.55, blue: 0.56, alpha: 1))!.draw(in: tile, angle: 60)

    // a key lying diagonally: ring, shaft and two teeth
    let turn = NSAffineTransform()
    turn.translateX(by: 512, yBy: 512)
    turn.rotate(byDegrees: -45)
    turn.concat()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    shadow.shadowBlurRadius = 28
    shadow.shadowOffset = NSSize(width: 0, height: -14)
    shadow.set()

    NSGraphicsContext.current!.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
    NSColor.white.setFill()
    for part in [NSRect(x: -40, y: -46, width: 340, height: 92), NSRect(x: 130, y: -148, width: 62, height: 130), NSRect(x: 232, y: -122, width: 62, height: 104)] {
        NSBezierPath(roundedRect: part, xRadius: 24, yRadius: 24).fill()
    }
    let ring = NSBezierPath(ovalIn: NSRect(x: -290, y: -150, width: 300, height: 300))
    ring.append(NSBezierPath(ovalIn: NSRect(x: -205, y: -65, width: 130, height: 130)).reversed)
    ring.fill()
    NSGraphicsContext.current!.cgContext.endTransparencyLayer()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try draw(CGFloat(base)).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try draw(CGFloat(base * 2)).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try tool.run()
tool.waitUntilExit()
try FileManager.default.removeItem(at: iconset)
exit(tool.terminationStatus)
