import AppKit

/// The app's mark, drawn in code: a pulse leaving a centre point.
///
/// That is literally what Encore does — it emits an input, again and again —
/// so at rest the rings sit still, and while something is running they travel
/// outward and fade. The colour says *what* is running.
///
/// Drawing it rather than shipping artwork means the Finder icon and the
/// animated frames come from the same function and cannot drift apart.
enum IconArt {
    enum State {
        case idle, repeating, recording, playing

        var tint: NSColor {
            switch self {
            case .idle: return NSColor(srgbRed: 0.45, green: 0.60, blue: 0.85,
                                       alpha: 1)
            case .repeating: return NSColor(srgbRed: 0.20, green: 0.60,
                                            blue: 1.00, alpha: 1)
            case .recording: return NSColor(srgbRed: 1.00, green: 0.32,
                                            blue: 0.33, alpha: 1)
            case .playing: return NSColor(srgbRed: 0.24, green: 0.80,
                                          blue: 0.44, alpha: 1)
            }
        }

        var moving: Bool { self != .idle }
    }

    static func image(size: CGFloat, state: State, phase: Double) -> NSImage {
        NSImage(size: NSSize(width: size, height: size),
                flipped: false) { _ in
            draw(size: size, state: state, phase: phase)
            return true
        }
    }

    private static func draw(size: CGFloat, state: State, phase: Double) {
        // macOS app icons occupy about 80% of their canvas; the margin is
        // where the Dock draws the running dot.
        let inset = size * 0.10
        let tile = NSRect(x: inset, y: inset,
                          width: size - inset * 2, height: size - inset * 2)
        let corner = tile.width * 0.224

        let body = NSBezierPath(roundedRect: tile,
                                xRadius: corner, yRadius: corner)

        // lifts the tile off whatever it sits on
        NSGraphicsContext.saveGraphicsState()
        let lift = NSShadow()
        lift.shadowColor = NSColor(white: 0, alpha: 0.75)
        lift.shadowBlurRadius = tile.width * 0.07
        lift.shadowOffset = NSSize(width: 0, height: -tile.width * 0.035)
        lift.set()
        NSColor.black.setFill()
        body.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGradient(colors: [
            NSColor(srgbRed: 0.24, green: 0.25, blue: 0.29, alpha: 1),
            NSColor(srgbRed: 0.03, green: 0.03, blue: 0.05, alpha: 1),
        ])?.draw(in: body, angle: -90)

        NSGraphicsContext.saveGraphicsState()
        body.addClip()
        // light catching the top half
        NSGradient(colors: [NSColor(white: 1, alpha: 0.06),
                            NSColor(white: 1, alpha: 0)])?
            .draw(in: NSRect(x: tile.minX, y: tile.midY,
                             width: tile.width, height: tile.height / 2),
                  angle: -90)
        // a shallow dish the rings sit in
        let well = NSPoint(x: tile.midX, y: tile.midY)
        NSGradient(colors: [NSColor(white: 0, alpha: 0.55),
                            NSColor(white: 0, alpha: 0)])?
            .draw(fromCenter: well, radius: 0, toCenter: well,
                  radius: tile.width * 0.46, options: [])
        NSGraphicsContext.restoreGraphicsState()

        // bevelled edge: a thin ring that fades from lit at the top to shaded at the bottom
        let rim = tile.width * 0.012
        let edge = NSBezierPath(roundedRect: tile, xRadius: corner, yRadius: corner)
        edge.append(NSBezierPath(roundedRect: tile.insetBy(dx: rim, dy: rim),
                                 xRadius: corner - rim, yRadius: corner - rim))
        edge.windingRule = .evenOdd
        NSGradient(colors: [NSColor(white: 1, alpha: 0.24), NSColor(white: 1, alpha: 0.04),
                            NSColor(white: 0, alpha: 0.45)])?.draw(in: edge, angle: -90)

        let centre = NSPoint(x: tile.midX, y: tile.midY)
        let tint = state.tint
        let nearest = tile.width * 0.09
        let furthest = tile.width * 0.42
        let rings = 3

        // A soft halo behind the mark, brighter while something is running
        // — the glow itself carries the same "is it working" signal as the
        // pulse does.
        let haloStrength: CGFloat = state.moving ? 0.40 : 0.20
        let haloRadius = furthest * 1.7
        NSGradient(colors: [
            tint.withAlphaComponent(haloStrength),
            tint.withAlphaComponent(0),
        ])?.draw(fromCenter: centre, radius: 0,
                 toCenter: centre, radius: haloRadius, options: [])

        // Everything from here out glows: a soft blurred shadow in the
        // same colour, cast with zero offset so it reads as light rather
        // than a drop shadow.
        NSGraphicsContext.saveGraphicsState()
        let glow = NSShadow()
        glow.shadowColor = tint.withAlphaComponent(state.moving ? 0.85 : 0.55)
        glow.shadowBlurRadius = tile.width * (state.moving ? 0.09 : 0.06)
        glow.shadowOffset = .zero
        glow.set()

        for index in 0..<rings {
            var travelled = phase + Double(index) / Double(rings)
            travelled -= floor(travelled)
            // At rest the rings hold fixed positions instead of pulsing.
            let position = state.moving
                ? travelled
                : 0.22 + Double(index) / Double(rings) * 0.55
            let radius = nearest + (furthest - nearest) * CGFloat(position)
            // Fade in as it leaves the centre and out as it reaches the edge,
            // so a ring never sits as a bright blob on top of the dot.
            let arc = sin(Double.pi * position)
            let fade = CGFloat(arc) * (state.moving ? 0.95 : 0.40)
            let ring = NSBezierPath(ovalIn: NSRect(
                x: centre.x - radius, y: centre.y - radius,
                width: radius * 2, height: radius * 2))
            let thickness = tile.width * 0.055 * (1 - CGFloat(position) * 0.55)
            ring.lineWidth = thickness
            tint.withAlphaComponent(fade).setStroke()
            ring.stroke()

            // shade each ring like a rounded tube: lit on top, dark underneath
            let band = NSBezierPath(ovalIn: NSRect(
                x: centre.x - radius - thickness / 2, y: centre.y - radius - thickness / 2,
                width: radius * 2 + thickness, height: radius * 2 + thickness))
            band.append(NSBezierPath(ovalIn: NSRect(
                x: centre.x - radius + thickness / 2, y: centre.y - radius + thickness / 2,
                width: radius * 2 - thickness, height: radius * 2 - thickness)))
            band.windingRule = .evenOdd
            NSGraphicsContext.saveGraphicsState()
            NSShadow().set()   // the shading shouldn't add to the glow
            NSGradient(colors: [NSColor(white: 1, alpha: 0.5 * fade),
                                NSColor(white: 1, alpha: 0),
                                NSColor(white: 0, alpha: 0.45 * fade)])?
                .draw(in: band, angle: -90)
            NSGraphicsContext.restoreGraphicsState()
        }

        let dot = tile.width * 0.070
        tint.setFill()
        NSBezierPath(ovalIn: NSRect(x: centre.x - dot, y: centre.y - dot,
                                    width: dot * 2, height: dot * 2)).fill()
        NSGraphicsContext.restoreGraphicsState()

        NSColor(white: 1, alpha: 0.55).setFill()
        let core = dot * 0.34
        NSBezierPath(ovalIn: NSRect(x: centre.x - core, y: centre.y - core,
                                    width: core * 2, height: core * 2)).fill()
    }

    /// A contact sheet: the four states on top, one animation cycle below.
    static func exportPreview(to path: String) {
        let cell: CGFloat = 132
        let states: [(String, State)] = [("idle", .idle),
                                         ("repeat", .repeating),
                                         ("record", .recording),
                                         ("play", .playing)]
        let steps = 6
        let width = cell * CGFloat(max(states.count, steps))
        let height = cell * 2
        let sheet = NSImage(size: NSSize(width: width, height: height),
                            flipped: false) { _ in
            NSColor(white: 0.13, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            for (index, entry) in states.enumerated() {
                image(size: cell, state: entry.1, phase: 0).draw(
                    in: NSRect(x: CGFloat(index) * cell, y: cell,
                               width: cell, height: cell))
            }
            for step in 0..<steps {
                let phase = Double(step) / Double(steps)
                image(size: cell, state: .playing, phase: phase).draw(
                    in: NSRect(x: CGFloat(step) * cell, y: 0,
                               width: cell, height: cell))
            }
            return true
        }
        guard let tiff = sheet.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:])
        else { return }
        try? png.write(to: URL(fileURLWithPath: path))
        print("preview written to \(path)")
    }

    /// Writes the resting mark out as a .iconset for `iconutil`.
    static func exportIconset(to folder: String) {
        let sizes: [(String, CGFloat)] = [
            ("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64),
            ("128x128", 128), ("128x128@2x", 256), ("256x256", 256),
            ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024),
        ]
        try? FileManager.default.createDirectory(
            atPath: folder, withIntermediateDirectories: true)
        for (name, px) in sizes {
            let image = image(size: px, state: .idle, phase: 0)
            guard let tiff = image.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:])
            else { continue }
            try? png.write(to: URL(fileURLWithPath:
                "\(folder)/icon_\(name).png"))
        }
        print("exported iconset to \(folder)")
    }
}
