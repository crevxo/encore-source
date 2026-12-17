import AppKit

// Finder overlays the app, Applications shortcut and accessible text guide.
let size = CGSize(width: 640, height: 472)
func up(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: size.height - p.y) }   // Finder counts from the top
func c(_ h: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
}

let args = CommandLine.arguments
let scale = CGFloat(Double(args[2]) ?? 1)
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = size
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let cg = NSGraphicsContext.current!.cgContext

NSGradient(colors: [c(0xFFFFFF), c(0xF5F6FB)])!.draw(in: CGRect(origin: .zero, size: size), angle: -90)
let middle = up(CGPoint(x: 320, y: 200))
NSGradient(colors: [c(0xA23845, 0.10), c(0xA23845, 0)])!.draw(fromCenter: middle, radius: 0, toCenter: middle, radius: 330, options: [])

// Between the icons, which sit at (170, 146) and (470, 146).
let start = up(CGPoint(x: 250, y: 142)), end = up(CGPoint(x: 392, y: 142)), bend = up(CGPoint(x: 321, y: 116))
cg.setStrokeColor(c(0xA23845, 0.55).cgColor); cg.setLineWidth(1.5); cg.setLineCap(.round); cg.setLineJoin(.round)
cg.move(to: start); cg.addQuadCurve(to: end, control: bend); cg.strokePath()
let angle = atan2(end.y - bend.y, end.x - bend.x)
for side in [-1.0, 1.0] {
    let a = angle + .pi + side * 0.55
    cg.move(to: end); cg.addLine(to: CGPoint(x: end.x + cos(a) * 9, y: end.y + sin(a) * 9))
}
cg.strokePath()

func line(_ string: String, _ top: CGFloat, _ points: CGFloat, _ weight: NSFont.Weight,
          x: CGFloat? = nil, color: UInt32 = 0x242640) {
    let text = NSAttributedString(string: string, attributes: [
        .font: NSFont.systemFont(ofSize: points, weight: weight), .foregroundColor: c(color)])
    let left = x ?? (size.width - text.size().width) / 2
    precondition(left >= 0 && left + text.size().width < size.width)
    text.draw(at: CGPoint(x: left, y: size.height - top - text.size().height))
}

line("Drag Encore into Applications", 24, 19, .semibold)
line("Then open Encore from Applications.", 51, 14, .regular)
c(0xFFFFFF, 0.76).setFill()
NSBezierPath(roundedRect: NSRect(x: 24, y: 27, width: 592, height: 181),
             xRadius: 19, yRadius: 19).fill()
// Center the document and its Finder caption in the right column.
c(0x242640, 0.10).setFill()
NSRect(x: 420, y: 47, width: 1, height: 141).fill()
line("If Apple can’t verify Encore", 283, 16, .semibold, x: 46)
line("Only continue if you trust this download.", 308, 13, .regular, x: 46)
let steps = ["Dismiss the alert and open System Settings.",
             "Choose Privacy & Security. Scroll to Security.",
             "Click Open Anyway beside Encore and confirm."]
for (index, step) in steps.enumerated() {
    let top = CGFloat(338 + 29 * index)
    c(0xA23845).setFill()
    NSBezierPath(ovalIn: NSRect(x: 46, y: size.height - top - 20, width: 20, height: 20)).fill()
    line(String(index + 1), top + 2, 12, .bold, x: 52, color: 0xFFFFFF)
    line(step, top + 1, 14, .medium, x: 76)
}

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
