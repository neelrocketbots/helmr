import AppKit
import SwiftUI
import Testing
@testable import HelmrUI

/// A view whose height is a fraction of a point, like the setup window's Connect page (228.5).
private struct HalfPointTall: View {
    var body: some View {
        Color.clear.frame(width: 100, height: 40.5)
    }
}

/// A window sized by its content's preferred size cannot be a fraction of a point tall. Content that
/// asks for 228.5 got 228, asked again, and AppKit gave up with "more Update Constraints in Window
/// passes than there are views in the window": Helmr crashed on its first launch.
@MainActor @Test func hostedContentAsksForWholePoints() {
    let bare = NSHostingController(rootView: HalfPointTall())
    #expect(bare.sizeThatFits(in: CGSize(width: 1000, height: 1000)).height == 40.5) // the problem

    let host = NSHostingController(rootView: WholePoints { HalfPointTall() })
    #expect(host.sizeThatFits(in: CGSize(width: 1000, height: 1000)) == CGSize(width: 100, height: 41))
    // Offered a little less than it wants, it still asks for the whole-point size, so the window settles.
    #expect(host.sizeThatFits(in: CGSize(width: 100, height: 40)) == CGSize(width: 100, height: 41))
}
