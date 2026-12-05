import AppKit
import HelmrCore

/// Helmr's menu bar icon: a ship's wheel, with a heavy rim, six spokes, round grips and a solid hub.
///
/// Drawn as vectors, so it is sharp at every scale, and returned as a template image, so macOS
/// tints it for any menu bar and either appearance. The worst state among all runners shows as a
/// badge in the lower right, with its own shape for each state, so colour is never the signal.
/// When every runner will run, there is no badge: just the wheel.
public enum MenuBarIcon {
    /// The size of a menu bar image, in points.
    public static let size = NSSize(width: 18, height: 18)

    /// The badge's SF Symbol for a tone, or nil for none.
    public static func badgeSymbol(for tone: Answer.Tone) -> String? {
        switch tone {
        case .good: nil
        case .working: "arrow.triangle.2.circlepath"
        case .paused: "pause.fill"
        case .unknown: "questionmark"
        case .warning: "exclamationmark"
        case .bad: "xmark"
        }
    }

    public static func image(for tone: Answer.Tone) -> NSImage {
        let badge = badgeSymbol(for: tone).flatMap { name in
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 6, weight: .black))
        }
        let image = NSImage(size: size, flipped: false) { _ in
            guard let context = NSGraphicsContext.current else { return false }
            if badge != nil {
                // Make room: the wheel shrinks toward the upper left, so the badge only nicks its grips.
                context.saveGraphicsState()
                badgedTransform.concat()
                draw(menuWheel, in: context.cgContext, color: .black)
                context.restoreGraphicsState()
            } else {
                draw(menuWheel, in: context.cgContext, color: .black)
            }
            context.compositingOperation = .sourceOver
            if let badge {
                // A ring of empty space around the badge, so it reads apart from the wheel.
                NSColor.black.setFill()
                context.compositingOperation = .clear
                NSBezierPath(ovalIn: badgeRect.insetBy(dx: -clearMargin, dy: -clearMargin)).fill()
                context.compositingOperation = .sourceOver
                NSBezierPath(ovalIn: badgeRect).fill()
                // The symbol is cut out of the filled badge.
                let glyph = badge.size
                let scale = min(5.2 / glyph.width, 5.2 / glyph.height)
                let drawn = NSSize(width: glyph.width * scale, height: glyph.height * scale)
                let rect = NSRect(x: badgeRect.midX - drawn.width / 2, y: badgeRect.midY - drawn.height / 2,
                                  width: drawn.width, height: drawn.height)
                badge.draw(in: rect, from: .zero, operation: .destinationOut, fraction: 1)
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The empty space around the badge, in points.
    static let clearMargin: CGFloat = 0.9

    /// How much the wheel shrinks, toward the upper left, to make room for a badge.
    static let badgedScale: CGFloat = 0.85

    /// The wheel's placement when badged: shrunk toward the upper left corner.
    static var badgedTransform: NSAffineTransform {
        let transform = NSAffineTransform()
        transform.translateX(by: 0, yBy: 18 * (1 - badgedScale))
        transform.scale(by: badgedScale)
        return transform
    }

    /// Where the badge sits: the lower right corner.
    static let badgeRect = NSRect(x: 11, y: 0, width: 7, height: 7)

    /// A ship's wheel on the 18-point grid, centred at (9, 9). Six spokes run from the hub past the
    /// rim to round grips.
    struct Wheel {
        /// The first spoke's angle, in degrees anticlockwise from three o'clock.
        var rotation: CGFloat
        var radius: CGFloat
        var rimWidth: CGFloat
        var spokeWidth: CGFloat
        var hub: CGFloat
        /// How far the spokes reach from the centre; the grips sit at their ends.
        var reach: CGFloat
        /// The grips' radius.
        var grip: CGFloat
    }

    /// The menu bar wheel: heavy enough that rim, spokes and grips stay apart at 18 points, at 1x,
    /// and when shrunk for a badge.
    static let menuWheel = Wheel(rotation: 20, radius: 4.75, rimWidth: 1.75, spokeWidth: 1.10, hub: 1.50,
                                 reach: 7.65, grip: 0.85)

    static func draw(_ wheel: Wheel, in context: CGContext, color: CGColor) {
        context.saveGState()
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(wheel.rimWidth)
        context.strokeEllipse(in: CGRect(x: 9 - wheel.radius, y: 9 - wheel.radius,
                                         width: wheel.radius * 2, height: wheel.radius * 2))
        context.fillEllipse(in: CGRect(x: 9 - wheel.hub, y: 9 - wheel.hub, width: wheel.hub * 2, height: wheel.hub * 2))
        for spoke in 0..<6 {
            let angle = (wheel.rotation + CGFloat(spoke) * 60) * .pi / 180
            func point(_ distance: CGFloat) -> CGPoint {
                CGPoint(x: 9 + cos(angle) * distance, y: 9 + sin(angle) * distance)
            }
            context.setLineWidth(wheel.spokeWidth)
            context.move(to: CGPoint(x: 9, y: 9))
            context.addLine(to: point(wheel.reach))
            context.strokePath()
            // A grip: a short, thick stroke with round ends at the end of the spoke.
            context.setLineWidth(wheel.grip * 2)
            context.move(to: point(wheel.reach - 0.2))
            context.addLine(to: point(wheel.reach))
            context.strokePath()
        }
        context.restoreGState()
    }

    /// The app icon: the same wheel in navy on an ocean-blue rounded square that follows the macOS icon
    /// grid (an 824-pixel body on a 1024-pixel canvas). At 32 pixels and below it is the bolder
    /// menu bar wheel, and at 64 and below it has no shadow, so it stays legible.
    public static func appIcon(pixels: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let tiny = pixels <= 32
        context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        context.interpolationQuality = .high
        let body = appIconBody(CGRect(x: 100, y: 100, width: 824, height: 824), radius: 185)

        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.3))
        context.setFillColor(iconDeep)
        context.addPath(body)
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(body)
        context.clip()
        if let gradient = CGGradient(colorsSpace: space, colors: [iconLight, iconDeep] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
        }
        if pixels > 64 {
            context.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: CGColor(gray: 0, alpha: 0.23))
        }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        let unit: CGFloat = pixels <= 16 ? 47 : (tiny ? 45 : 41.5)
        let centreY: CGFloat = tiny ? 512 : 535
        context.translateBy(x: 512 - 9 * unit, y: centreY - 9 * unit)
        context.scaleBy(x: unit, y: unit)
        let wheel: Wheel = switch pixels {
        case ...16: Wheel(rotation: 0, radius: 4.80, rimWidth: 1.25, spokeWidth: 1.40, hub: 1.25, reach: 7.30, grip: 0.88)
        case ...32: Wheel(rotation: 20, radius: 4.75, rimWidth: 1.45, spokeWidth: 1.20, hub: 1.40, reach: 7.45, grip: 0.96)
        default: Wheel(rotation: 30, radius: 4.90, rimWidth: 1.12, spokeWidth: 0.65, hub: 1.35, reach: 6.90, grip: 0.62)
        }
        draw(wheel, in: context, color: iconInk)
        context.endTransparencyLayer()
        context.restoreGState()
        return context.makeImage()
    }

    private static let iconLight = CGColor(srgbRed: 0x5B / 255, green: 0x92 / 255, blue: 0xF0 / 255, alpha: 1)
    private static let iconDeep = CGColor(srgbRed: 0x2A / 255, green: 0x62 / 255, blue: 0xCC / 255, alpha: 1)
    private static let iconInk = CGColor(srgbRed: 0x0E / 255, green: 0x1B / 255, blue: 0x33 / 255, alpha: 1)

    /// The app icon's file names in the asset catalog, with their sizes in pixels.
    public static let appIconFiles: [(name: String, pixels: Int)] = [
        ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
        ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
        ("icon_512x512", 512), ("icon_512x512@2x", 1024),
    ]

    /// A rounded square with continuous corners, like a macOS app icon's.
    private static func appIconBody(_ r: CGRect, radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let k = radius * 1.25
        let (x0, y0, x1, y1) = (r.minX, r.minY, r.maxX, r.maxY)
        path.move(to: CGPoint(x: x0 + k, y: y0))
        path.addLine(to: CGPoint(x: x1 - k, y: y0))
        path.addCurve(to: CGPoint(x: x1, y: y0 + k), control1: CGPoint(x: x1 - k * 0.45, y: y0),
                      control2: CGPoint(x: x1, y: y0 + k * 0.45))
        path.addLine(to: CGPoint(x: x1, y: y1 - k))
        path.addCurve(to: CGPoint(x: x1 - k, y: y1), control1: CGPoint(x: x1, y: y1 - k * 0.45),
                      control2: CGPoint(x: x1 - k * 0.45, y: y1))
        path.addLine(to: CGPoint(x: x0 + k, y: y1))
        path.addCurve(to: CGPoint(x: x0, y: y1 - k), control1: CGPoint(x: x0 + k * 0.45, y: y1),
                      control2: CGPoint(x: x0, y: y1 - k * 0.45))
        path.addLine(to: CGPoint(x: x0, y: y0 + k))
        path.addCurve(to: CGPoint(x: x0 + k, y: y0), control1: CGPoint(x: x0, y: y0 + k * 0.45),
                      control2: CGPoint(x: x0 + k * 0.45, y: y0))
        path.closeSubpath()
        return path
    }
}
