import AppKit

/// The menu bar picture: the EP-2350 itself at 18 pt, to TE's proportions: dark grille over a light body,
/// the handle wedge on the left, three side buttons, the cable left of centre. A template image, so macOS tints it.
func micIcon(squeezed: Bool) -> NSImage {
    let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
        NSColor.black.setFill(); NSColor.black.setStroke()
        let dev = NSBezierPath(roundedRect: NSRect(x: 5.5, y: 1, width: 9, height: 14.5), xRadius: 1.7, yRadius: 1.7)
        dev.append(NSBezierPath(roundedRect: NSRect(x: 6.5, y: 9.25, width: 7, height: 5.25), xRadius: 0.8, yRadius: 0.8))   // the body is an outline
        for y in [2.9, 4.8, 6.7] { for x in [7.5, 9.4, 11.3] { dev.append(NSBezierPath(ovalIn: NSRect(x: x - 0.6, y: y - 0.6, width: 1.2, height: 1.2))) } }
        for y in [2.3, 5.1] { dev.append(NSBezierPath(roundedRect: NSRect(x: 12.6, y: y, width: 0.8, height: 2.2), xRadius: 0.4, yRadius: 0.4)) }   // the two light strips
        dev.windingRule = .evenOdd; dev.fill()
        for y in [2.6, 5.9, 11.6] { NSBezierPath(roundedRect: NSRect(x: 14, y: y, width: 1.5, height: 1.6), xRadius: 0.45, yRadius: 0.45).fill() }
        NSBezierPath(rect: NSRect(x: 7.5, y: 15.5, width: 1.5, height: 2.5)).fill()
        let h = NSBezierPath(), tip = squeezed ? 3.8 : 2.3   // a squeeze pulls the wedge in
        h.move(to: NSPoint(x: 4.6, y: 2.9)); h.line(to: NSPoint(x: tip, y: 3.9)); h.line(to: NSPoint(x: 4.2, y: 10.9)); h.line(to: NSPoint(x: 4.6, y: 11.3)); h.close()
        h.lineJoinStyle = .round; h.lineWidth = 0.6; h.fill(); h.stroke()
        return true
    }
    img.isTemplate = true
    img.accessibilityDescription = "FX MIC"
    return img
}
