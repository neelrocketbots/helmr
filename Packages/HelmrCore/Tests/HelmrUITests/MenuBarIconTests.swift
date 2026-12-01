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
        #expect(ink > 300, "\(tone) draws the head") // of 1,296 pixels at 2x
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

/// Opt-in: writes a preview sheet of every state on light and dark menu bars, at 2x and enlarged.
/// HELMR_MENUBAR_ICON_DIR=<folder>
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["HELMR_MENUBAR_ICON_DIR"] != nil))
func rendersTheMenuBarIconSheet() throws {
    let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["HELMR_MENUBAR_ICON_DIR"]))
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let cell: CGFloat = 40, big: CGFloat = 8
    let size = NSSize(width: cell * CGFloat(tones.count), height: cell * 2 + 18 * big)
    let sheet = NSImage(size: size, flipped: false) { _ in
        for (row, dark) in [false, true].enumerated() {
            let y = 18 * big + cell * CGFloat(1 - row)
            (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
            NSRect(x: 0, y: y, width: size.width, height: cell).fill()
            for (column, tone) in tones.enumerated() {
                let tinted = NSImage(size: MenuBarIcon.size, flipped: false) { rect in
                    MenuBarIcon.image(for: tone).draw(in: rect)
                    (dark ? NSColor.white : NSColor.black).setFill()
                    rect.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(in: NSRect(x: CGFloat(column) * cell + 11, y: y + 11, width: 18, height: 18))
            }
        }
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: size.width, height: 18 * big).fill()
        let large = MenuBarIcon.image(for: .good)
        large.draw(in: NSRect(x: (size.width - 18 * big) / 2, y: 0, width: 18 * big, height: 18 * big))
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
