import AppKit
import HelmrCore

/// Helmr's menu bar icon: a horned bull's head, the minotaur that keeps watch over the runners.
///
/// Drawn as vectors, so it is sharp at every scale, and returned as a template image, so macOS
/// tints it for any menu bar and either appearance. The worst state among all runners shows as a
/// badge in the lower right, with its own shape for each state, so colour is never the signal.
/// When every runner will run, there is no badge: just the head.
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
            for part in head() { part.fill() }
            context.compositingOperation = .clear
            for hole in cutOuts() { hole.fill() }
            context.compositingOperation = .sourceOver
            if let badge {
                // A ring of empty space around the badge, so it reads apart from the head.
                context.compositingOperation = .clear
                NSBezierPath(ovalIn: badgeRect.insetBy(dx: -1.2, dy: -1.2)).fill()
                context.compositingOperation = .sourceOver
                NSBezierPath(ovalIn: badgeRect).fill()
                // The symbol is cut out of the filled badge.
                let glyph = badge.size
                let scale = min(5.6 / glyph.width, 5.6 / glyph.height)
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

    /// Where the badge sits: the lower right, over the head's cheek.
    static let badgeRect = NSRect(x: 10.2, y: 0.2, width: 7.6, height: 7.6)

    /// The bull's head: two horns sweeping up and out, ears, a broad brow and a narrowing muzzle.
    static func head() -> [NSBezierPath] {
        var parts: [NSBezierPath] = []
        let path = NSBezierPath()

        // The face, as one outline: brow, cheeks, muzzle. Its own bottom-left origin, y up.
        path.move(to: NSPoint(x: 4.6, y: 11.2))
        path.curve(to: NSPoint(x: 13.4, y: 11.2), controlPoint1: NSPoint(x: 6.6, y: 12.4),
                   controlPoint2: NSPoint(x: 11.4, y: 12.4))
        path.curve(to: NSPoint(x: 12.4, y: 4.6), controlPoint1: NSPoint(x: 14.2, y: 9.2),
                   controlPoint2: NSPoint(x: 13.4, y: 6.4))
        path.curve(to: NSPoint(x: 9.0, y: 1.0), controlPoint1: NSPoint(x: 12.2, y: 2.2),
                   controlPoint2: NSPoint(x: 10.8, y: 1.0))
        path.curve(to: NSPoint(x: 5.6, y: 4.6), controlPoint1: NSPoint(x: 7.2, y: 1.0),
                   controlPoint2: NSPoint(x: 5.8, y: 2.2))
        path.curve(to: NSPoint(x: 4.6, y: 11.2), controlPoint1: NSPoint(x: 4.6, y: 6.4),
                   controlPoint2: NSPoint(x: 3.8, y: 9.2))
        path.close()
        parts.append(path)

        // The horns: thick at the brow, sweeping out and curling up to a point.
        for side in [-1.0, 1.0] {
            func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: 9 + side * x, y: y) }
            let horn = NSBezierPath()
            horn.move(to: p(2.0, 11.6))
            horn.curve(to: p(8.0, 17.2), controlPoint1: p(5.6, 12.4), controlPoint2: p(7.6, 14.2))
            horn.curve(to: p(5.2, 9.6), controlPoint1: p(8.8, 14.0), controlPoint2: p(8.0, 10.2))
            horn.close()
            parts.append(horn)
        }

        // The ears: small flaps below the horns.
        for side in [-1.0, 1.0] {
            func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: 9 + side * x, y: y) }
            let ear = NSBezierPath()
            ear.move(to: p(4.4, 10.0))
            ear.curve(to: p(4.6, 7.8), controlPoint1: p(7.4, 10.4), controlPoint2: p(7.0, 8.2))
            ear.close()
            parts.append(ear)
        }
        return parts
    }

    /// The eyes, angled down toward the nose, and the nostrils, cleared out of the face.
    static func cutOuts() -> [NSBezierPath] {
        var holes: [NSBezierPath] = []
        for side in [-1.0, 1.0] {
            func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: 9 + side * x, y: y) }
            let eye = NSBezierPath()
            eye.move(to: p(3.7, 8.9))
            eye.line(to: p(1.2, 7.8))
            eye.line(to: p(1.4, 7.0))
            eye.line(to: p(3.6, 7.9))
            eye.close()
            holes.append(eye)
            holes.append(NSBezierPath(ovalIn: NSRect(x: 9 + side * 1.1 - 0.45, y: 2.5, width: 0.9, height: 0.9)))
        }
        return holes
    }

}
