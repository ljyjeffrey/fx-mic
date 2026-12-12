import AppKit

// Draws the app's icon (the menu bar mic on a light plate tile) and writes AppIcon.iconset: `build.sh` turns it into AppIcon.icns.
@main struct AppIconMaker {
    static func main() {
        let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
        try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()   // everything below is in a 1024 box
            let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
            NSGraphicsContext.saveGraphicsState()
            let sh = NSShadow(); sh.shadowColor = NSColor(white: 0, alpha: 0.32); sh.shadowBlurRadius = 24 * CGFloat(px) / 1024; sh.shadowOffset = NSSize(width: 0, height: -12 * CGFloat(px) / 1024); sh.set()
            NSColor(white: 0.9, alpha: 1).setFill(); tile.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGradient(starting: NSColor(red: 0.97, green: 0.96, blue: 0.945, alpha: 1), ending: NSColor(red: 0.83, green: 0.82, blue: 0.80, alpha: 1))!.draw(in: tile, angle: -90)
            NSColor(white: 1, alpha: 0.9).setStroke(); let rim = NSBezierPath(roundedRect: NSRect(x: 104, y: 104, width: 816, height: 816), xRadius: 182, yRadius: 182); rim.lineWidth = 6; rim.stroke()
            // the same drawing as the menu bar, 18 units -> 640 px, centred
            let u: CGFloat = 640.0 / 18, o: CGFloat = 192
            micIcon(squeezed: false).draw(in: NSRect(x: o, y: o, width: 640, height: 640), from: .zero, operation: .sourceOver, fraction: 0.9)
            NSColor(red: 1, green: 0.353, blue: 0.122, alpha: 1).setFill()   // the orange effect button
            NSBezierPath(roundedRect: NSRect(x: o + 14 * u, y: 1024 - o - (2.6 + 1.6) * u, width: 1.5 * u, height: 1.6 * u), xRadius: 0.45 * u, yRadius: 0.45 * u).fill()
            NSGraphicsContext.current = nil
            try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
        }
    }
}
