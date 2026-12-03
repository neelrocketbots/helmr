import AppKit
import SwiftUI

/// Helmr's accent: the ochre of the app icon and the homepage.
///
/// Set where a view uses the accent (the prominent button, switches, a selected row, a link),
/// not around a whole window: a window-wide tint also colours the labels of ordinary bordered
/// buttons, which the system accent leaves alone. The app's asset catalog has the same colour as
/// its AccentColor, for what macOS draws itself (focus rings, selection).
enum Brand {
    /// The homepage's ochre in dark mode. In light mode the same hue, deeper: the light ochre on
    /// white is 1.7:1, too faint for text and for a switch that is on.
    static let accent = Color(nsColor: dynamic(dark: 0xE8C66B, light: 0x8C6D12, name: "HelmrAccent"))

    /// Text on an accent fill. Dark ink on the light ochre (9.5:1), as on the homepage's button;
    /// white on the deep one (4.9:1).
    static let onAccent = Color(nsColor: dynamic(dark: 0x1B261F, light: 0xFFFFFF, name: "HelmrOnAccent"))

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
