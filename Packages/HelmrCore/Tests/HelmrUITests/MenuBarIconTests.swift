import AppKit
import ImageIO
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

/// The badge and its cleared margin sit beside the shrunken wheel, never on its rim: sample the
/// rim's centreline and count the ink.
@MainActor @Test func aBadgeLeavesTheRimWhole() throws {
    let scale: CGFloat = 4
    let s = MenuBarIcon.badgedScale
    let rim = MenuBarIcon.menuWheel.radius
    let centre = NSPoint(x: 9 * s, y: 18 * (1 - s) + 9 * s), radius = rim * s
    for tone in tones.dropFirst() {
        let pixels = try alpha(MenuBarIcon.image(for: tone), scale: scale)
        let width = Int(18 * scale)
        let samples = 144
        var ink = 0
        for i in 0..<samples {
            let angle = CGFloat(i) / CGFloat(samples) * 2 * .pi
            let point = NSPoint(x: centre.x + radius * cos(angle), y: centre.y + radius * sin(angle))
            let column = Int(point.x * scale), row = Int((18 - point.y) * scale)
            if pixels[row * width + column] > 128 { ink += 1 }
        }
        let fraction = Double(ink) / Double(samples)
        #expect(fraction >= 0.98, "\(tone) keeps the rim: \(fraction)")
    }
    // Unbadged, the whole rim is there.
    let pixels = try alpha(MenuBarIcon.image(for: .good), scale: scale)
    let width = Int(18 * scale)
    let whole = (0..<144).filter { i in
        let angle = CGFloat(i) / 144 * 2 * .pi
        return pixels[Int((18 - (9 + rim * sin(angle))) * scale) * width + Int((9 + rim * cos(angle)) * scale)] > 128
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

}

/// RGBA bytes of a CGImage, top row first.
private func rgba(_ image: CGImage) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = try #require(CGContext(
        data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return bytes
}

@MainActor @Test func theAppIconIsTheWheelOnBlue() throws {
    let image = try #require(MenuBarIcon.appIcon(pixels: 1024))
    #expect(image.width == 1024 && image.height == 1024)
    let bytes = try rgba(image)
    func pixel(_ x: Int, _ yFromBottom: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let i = ((1023 - yFromBottom) * 1024 + x) * 4
        return (bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3])
    }
    // The wheel is navy #0E1B33; the body is a gradient from #5B92F0 (top) to #2A62CC (bottom).
    func isNavy(_ p: (r: UInt8, g: UInt8, b: UInt8, a: UInt8)) -> Bool { p.a == 255 && p.r < 40 && p.g < 50 && p.b < 80 }
    func isBlue(_ p: (r: UInt8, g: UInt8, b: UInt8, a: UInt8)) -> Bool { p.a == 255 && p.b > 180 && p.r < 120 && p.g > 80 }
    // Outside the body: transparent.
    #expect(pixel(20, 1000).a == 0)
    // The wheel is centred at (512, 535) at 41.5 pixels a unit: a navy hub and rim, blue between
    // the spokes (which sit at 30, 90, 150... degrees, so 0 degrees falls between two).
    #expect(isNavy(pixel(512, 535)))
    #expect(isNavy(pixel(512 + Int(4.9 * 41.5), 535)))
    #expect(isBlue(pixel(512 + Int(2.5 * 41.5), 535)))
    // No badge: the lower right of the body is plain blue.
    #expect(isBlue(pixel(800, 180)))
}

/// Writes the asset catalog's app icon files, and a 1024-pixel preview, into HELMR_APP_ICON_DIR.
/// Point it at App/Assets.xcassets/AppIcon.appiconset to update the app's icon.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["HELMR_APP_ICON_DIR"] != nil))
func rendersTheAppIcon() throws {
    let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["HELMR_APP_ICON_DIR"]))
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for file in MenuBarIcon.appIconFiles {
        let image = try #require(MenuBarIcon.appIcon(pixels: file.pixels))
        let destination = try #require(CGImageDestinationCreateWithURL(
            directory.appendingPathComponent("\(file.name).png") as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}
