import AppKit
import Foundation
import Testing
@testable import HelmrUI

/// The colour's sRGB value as 0xRRGGBB, resolved for one appearance.
private func hex(_ color: NSColor, dark: Bool) -> Int {
    var value = 0
    NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
        let c = color.usingColorSpace(.sRGB)!
        value = Int((c.redComponent * 255).rounded()) << 16
            | Int((c.greenComponent * 255).rounded()) << 8
            | Int((c.blueComponent * 255).rounded())
    }
    return value
}

/// WCAG contrast ratio between two 0xRRGGBB colours.
private func contrast(_ a: Int, _ b: Int) -> Double {
    func linear(_ channel: Int) -> Double {
        let c = Double(channel) / 255
        return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    func luminance(_ v: Int) -> Double {
        0.2126 * linear((v >> 16) & 255) + 0.7152 * linear((v >> 8) & 255) + 0.0722 * linear(v & 255)
    }
    let (x, y) = (luminance(a), luminance(b))
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}

@Test func theAccentFillIsOceanBlue() {
    #expect(hex(Brand.accentFillColor, dark: true) == 0x2F6FDB)
    #expect(hex(Brand.accentFillColor, dark: false) == 0x1F5FD1)
}

@Test func whiteReadsOnTheAccentFill() {
    #expect(Brand.onAccent == .white)
    #expect(contrast(0xFFFFFF, hex(Brand.accentFillColor, dark: true)) >= 4.5)
    #expect(contrast(0xFFFFFF, hex(Brand.accentFillColor, dark: false)) >= 4.5)
}

@Test func theAccentAsTextReadsOnEveryPanelGrey() {
    let dark = hex(Brand.accentTextColor, dark: true)
    let light = hex(Brand.accentTextColor, dark: false)
    #expect(dark == 0x7FB0FF)
    #expect(light == 0x1F5FD1)
    // The darkest and lightest greys macOS draws behind panel text in each appearance.
    for background in [0x1E1E1E, 0x2B2B2B, 0x323232, 0x3A3A3A] { #expect(contrast(dark, background) >= 4.5) }
    for background in [0xFFFFFF, 0xF5F5F5, 0xECECEC, 0xE5E5E5] { #expect(contrast(light, background) >= 4.5) }
}

/// The fill is too dark to read as text on the dark panel, so no view may draw text or a symbol
/// with it: `foregroundStyle` takes `Brand.accentText`.
@Test func noViewDrawsTextInTheAccentFill() throws {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Sources/HelmrUI").standardized
    let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "Brand.swift" }
    #expect(!files.isEmpty)
    for file in files {
        let text = try String(contentsOf: file, encoding: .utf8)
        for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
        where line.contains("foregroundStyle") && line.contains("Brand.accent)") {
            Issue.record("\(file.lastPathComponent):\(number + 1) draws text in the accent fill: use Brand.accentText")
        }
    }
}
