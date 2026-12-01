import AppKit
import HelmrCore
import Testing
@testable import HelmrUI

private let tones: [Answer.Tone] = [.good, .working, .paused, .unknown, .warning, .bad]

/// The icon's pixels at 2x: alpha only, as a template image is drawn.
@MainActor private func alpha(_ image: NSImage, scale: CGFloat = 2) throws -> [UInt8] {
    let width = Int(image.size.width * scale), height = Int(image.size.height * scale)
    let rep = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32))
    rep.size = image.size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(origin: .zero, size: image.size))
    NSGraphicsContext.restoreGraphicsState()
    let data = try #require(rep.bitmapData)
    return (0..<(width * height)).map { data[$0 * 4 + 3] }
}

@MainActor @Test func theMenuBarIconIsATemplateOfMenuBarSize() throws {
    for tone in tones {
        let image = MenuBarIcon.image(for: tone)
        #expect(image.isTemplate, "\(tone)")
        #expect(image.size == NSSize(width: 18, height: 18), "\(tone)")
        let ink = try alpha(image).filter { $0 > 128 }.count
        #expect(ink > 200, "\(tone) draws the glyph") // of 1,296 pixels at 2x
    }
}

/// Colour is never the signal: each state has its own shape, and all is well shows no badge.
@MainActor @Test func eachStateHasItsOwnShape() throws {
    let drawn = try tones.map { try alpha(MenuBarIcon.image(for: $0)) }
    #expect(Set(drawn.map { $0.map(String.init).joined(separator: ",") }).count == tones.count)
    #expect(MenuBarIcon.badgeSymbol(for: .good) == nil)
    for tone in tones.dropFirst() {
        let name = try #require(MenuBarIcon.badgeSymbol(for: tone), "\(tone)")
        #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name) exists")
    }
}

/// With a badge the glyph's ring must stay (nearly) closed: sample its centreline and count the ink.
@MainActor @Test func aBadgeLeavesTheRingMostlyWhole() throws {
    let scale: CGFloat = 4
    let s = MenuBarIcon.badgedScale
    let centre = NSPoint(x: 9 * s, y: 18 * (1 - s) + 6.3 * s), radius = 4.1 * s
    let badge = MenuBarIcon.badgeRect.insetBy(dx: -MenuBarIcon.clearMargin, dy: -MenuBarIcon.clearMargin)
    for tone in tones.dropFirst() {
        let pixels = try alpha(MenuBarIcon.image(for: tone), scale: scale)
        let width = Int(18 * scale)
        let samples = 144
        var ink = 0
        for i in 0..<samples {
            let angle = CGFloat(i) / CGFloat(samples) * 2 * .pi
            let point = NSPoint(x: centre.x + radius * cos(angle), y: centre.y + radius * sin(angle))
            let column = Int(point.x * scale), row = Int((18 - point.y) * scale)
            if pixels[row * width + column] > 128 && !badge.contains(point) { ink += 1 }
        }
        let fraction = Double(ink) / Double(samples)
        #expect(fraction >= 0.75, "\(tone) keeps the ring: \(fraction)")
    }
    // Unbadged, the whole ring is there.
    let pixels = try alpha(MenuBarIcon.image(for: .good), scale: scale)
    let width = Int(18 * scale)
    let whole = (0..<144).filter { i in
        let angle = CGFloat(i) / 144 * 2 * .pi
        return pixels[Int((18 - (6.3 + 4.1 * sin(angle))) * scale) * width + Int((9 + 4.1 * cos(angle)) * scale)] > 128
    }.count
    #expect(whole == 144)
}

/// Opt-in: writes a sheet of the icon on light and dark menu bars, every state at 2x, the plain icon
/// at 1x, and one enlarged rendering. HELMR_MENUBAR_ICON_DIR=<folder>
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["HELMR_MENUBAR_ICON_DIR"] != nil))
func rendersTheMenuBarIconSheet() throws {
    let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["HELMR_MENUBAR_ICON_DIR"]))
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let cell: CGFloat = 40, big: CGFloat = 8
    let columns = tones.count + 1
    let size = NSSize(width: cell * CGFloat(columns), height: cell * 2 + 18 * big)

    func tinted(_ image: NSImage, dark: Bool) -> NSImage {
        NSImage(size: MenuBarIcon.size, flipped: false) { rect in
            image.draw(in: rect)
            (dark ? NSColor.white : NSColor.black).setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
    /// The icon rasterised at 1 pixel per point, as a 1x display would show it.
    func onePixelPerPoint(_ image: NSImage) throws -> NSImage {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 18, pixelsHigh: 18, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = MenuBarIcon.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: MenuBarIcon.size))
        NSGraphicsContext.restoreGraphicsState()
        let result = NSImage(size: MenuBarIcon.size)
        result.addRepresentation(rep)
        return result
    }

    let flat = try onePixelPerPoint(MenuBarIcon.image(for: .good))
    let sheet = NSImage(size: size, flipped: false) { _ in
        for (row, dark) in [false, true].enumerated() {
            let y = 18 * big + cell * CGFloat(1 - row)
            (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
            NSRect(x: 0, y: y, width: size.width, height: cell).fill()
            for (column, tone) in tones.enumerated() {
                tinted(MenuBarIcon.image(for: tone), dark: dark)
                    .draw(in: NSRect(x: CGFloat(column) * cell + 11, y: y + 11, width: 18, height: 18))
            }
            NSGraphicsContext.current?.imageInterpolation = .none
            tinted(flat, dark: dark)
                .draw(in: NSRect(x: CGFloat(tones.count) * cell + 11, y: y + 11, width: 18, height: 18))
            NSGraphicsContext.current?.imageInterpolation = .high
        }
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: size.width, height: 18 * big).fill()
        MenuBarIcon.image(for: .good).draw(in: NSRect(
            x: (size.width - 18 * big) / 2, y: 0, width: 18 * big, height: 18 * big))
        return true
    }
    let rep = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    sheet.draw(in: NSRect(origin: .zero, size: size))
    NSGraphicsContext.restoreGraphicsState()
    try #require(rep.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("menubar-icon.png"))

    // The README logo: 128 pt at 2x, transparent.
    let logoRep = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    logoRep.size = NSSize(width: 128, height: 128)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: logoRep)
    MenuBarIcon.logo(size: 128).draw(in: NSRect(x: 0, y: 0, width: 128, height: 128))
    NSGraphicsContext.restoreGraphicsState()
    try #require(logoRep.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("logo.png"))
}
