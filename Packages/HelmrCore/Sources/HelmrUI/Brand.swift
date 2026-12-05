import AppKit
import SwiftUI

/// Helmr's accent: the ocean blue of the app icon and the homepage.
///
/// Set where a view uses the accent (the prominent button, switches, a selected row, a link),
/// not around a whole window: a window-wide tint also colours the labels of ordinary bordered
/// buttons, which the system accent leaves alone. The app's asset catalog has the fill as its
/// AccentColor, for what macOS draws itself (focus rings, selection).
///
/// Two blues, because one cannot do both jobs in the dark appearance: the fill is deep enough to
/// carry white text, and too deep to read as text on the dark panel.
enum Brand {
    /// The fill: the prominent button, switches, a selection. White on it is 4.75:1 (dark) and
    /// 5.8:1 (light).
    static let accentFillColor = dynamic(dark: 0x2F6FDB, light: 0x1F5FD1, name: "HelmrAccent")

    /// The accent as text or a symbol: links, the back link, Copy, a selected checkmark. 5.2:1 or
    /// more on every dark panel grey; in light the fill itself, 4.6:1 or more on every light grey.
    static let accentTextColor = dynamic(dark: 0x7FB0FF, light: 0x1F5FD1, name: "HelmrAccentText")

    static let accent = Color(nsColor: accentFillColor)
    static let accentText = Color(nsColor: accentTextColor)

    /// Text on an accent fill.
    static let onAccent = Color.white

    private static func dynamic(dark: Int, light: Int, name: String) -> NSColor {
        NSColor(name: NSColor.Name(name)) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return rgb(isDark ? dark : light)
        }
    }

    private static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension View {
    /// The one action a screen leads with, filled with the accent.
    func prominentAction() -> some View {
        buttonStyle(.borderedProminent)
            .tint(Brand.accent)
            .foregroundStyle(Brand.onAccent)
    }
}
