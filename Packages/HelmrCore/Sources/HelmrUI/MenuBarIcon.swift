import AppKit
import HelmrCore

/// Helmr's menu bar icon: the sign of Taurus, a ring under a crescent of horns.
///
/// Drawn as vectors, so it is sharp at every scale, and returned as a template image, so macOS
/// tints it for any menu bar and either appearance. The worst state among all runners shows as a
/// badge in the lower right, with its own shape for each state, so colour is never the signal.
/// When every runner will run, there is no badge: just the glyph.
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
            NSColor.black.setFill()
            NSColor.black.setStroke()
            if badge != nil {
                // Make room: the glyph shrinks toward the upper left, so the badge only nicks its ring.
                context.saveGraphicsState()
                badgedTransform.concat()
                drawTaurus()
                context.restoreGraphicsState()
            } else {
                drawTaurus()
            }
            context.compositingOperation = .sourceOver
            if let badge {
                // A ring of empty space around the badge, so it reads apart from the glyph.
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

    /// How much the glyph shrinks, toward the upper left, to make room for a badge.
    static let badgedScale: CGFloat = 0.85

    /// The glyph's placement when badged: shrunk toward the upper left corner.
    static var badgedTransform: NSAffineTransform {
        let transform = NSAffineTransform()
        transform.translateX(by: 0, yBy: 18 * (1 - badgedScale))
        transform.scale(by: badgedScale)
        return transform
    }

    /// Where the badge sits: the lower right corner.
    static let badgeRect = NSRect(x: 11, y: 0, width: 7, height: 7)

    private static func stroked(_ path: NSBezierPath, width: CGFloat) {
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }

    private static func arc(center: NSPoint, radius: CGFloat, from: CGFloat, to: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        path.appendArc(withCenter: center, radius: radius, startAngle: from, endAngle: to)
        return path
    }

    /// The same glyph as a full-colour logo: filled with a gradient from bright teal to deep indigo,
    /// with a soft highlight along the horns, on a transparent background.
    public static func logo(size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let scale = size / 18
            let transform = NSAffineTransform()
            transform.scale(by: scale)
            transform.translateX(by: 0, yBy: 0.6) // centre the glyph's ink on the canvas
            transform.concat()
            NSColor.black.setFill()
            NSColor.black.setStroke()
            drawTaurus()
            // Colour only where the glyph has ink.
            NSGraphicsContext.current?.compositingOperation = .sourceAtop
            let bounds = NSRect(x: 0, y: 0, width: 18, height: 18)
            NSGradient(colors: [
                NSColor(srgbRed: 0.42, green: 0.93, blue: 0.86, alpha: 1),
                NSColor(srgbRed: 0.13, green: 0.68, blue: 0.80, alpha: 1),
                NSColor(srgbRed: 0.27, green: 0.31, blue: 0.82, alpha: 1),
            ], atLocations: [0, 0.45, 1], colorSpace: .sRGB)?.draw(in: bounds, angle: -90)
            NSGradient(colors: [NSColor(white: 1, alpha: 0.35), NSColor(white: 1, alpha: 0)])?
                .draw(in: NSRect(x: 0, y: 9, width: 18, height: 9), angle: 90 - 180)
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            return true
        }
    }

    /// The Taurus sign: a ring, crowned with a crescent of horns that opens upward.
    private static func drawTaurus() {
        stroked(NSBezierPath(ovalIn: NSRect(x: 9 - 4.1, y: 6.2 - 4.1 + 0.2, width: 8.2, height: 8.2)), width: 1.9)
        stroked(arc(center: NSPoint(x: 9, y: 16.4), radius: 6.0, from: 197, to: 343), width: 1.9)
    }
}
