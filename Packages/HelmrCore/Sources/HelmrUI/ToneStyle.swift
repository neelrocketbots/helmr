import HelmrCore
import SwiftUI

public extension Answer.Tone {
    /// A semantic system colour, so it follows light, dark and Increase Contrast.
    /// Colour is never the only signal: each tone also has its own symbol (`Answer.symbolName`).
    var color: Color {
        switch self {
        case .good: .green
        case .working: .blue
        case .warning: .orange
        case .bad: .red
        case .paused, .unknown: .secondary
        }
    }
}
