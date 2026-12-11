// Draws the app icon and writes Icon/Blink.icns. Run from the repo root: swift Icon/make-icon.swift
import AppKit

func png(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // Draw on Apple's 1024 grid: an 824 tile with 100 of margin.
    NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    func color(_ hex: Int) -> NSColor {
        NSColor(deviceRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    color(0x15181E).setFill()
    NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185).fill()
    color(0xFFFFFF).setFill()
    for x: CGFloat in [338, 686] { NSBezierPath(ovalIn: NSRect(x: x - 76, y: 436, width: 152, height: 152)).fill() }
    color(0xFFB020).setFill()
    NSBezierPath(roundedRect: NSRect(x: 447, y: 485, width: 130, height: 54), xRadius: 27, yRadius: 27).fill()
    return rep.representation(using: .png, properties: [:])!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("Blink-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try png(pixels: size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try png(pixels: size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let iconutil = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set.path, "-o", "Icon/Blink.icns"])
iconutil.waitUntilExit()
try? FileManager.default.removeItem(at: set)
exit(iconutil.terminationStatus)
