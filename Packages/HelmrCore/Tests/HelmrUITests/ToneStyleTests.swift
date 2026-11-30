import SwiftUI
import Testing
import HelmrCore
@testable import HelmrUI

@Test func tonesThatDifferInMeaningDifferInColour() {
    let tones: [Answer.Tone] = [.good, .working, .warning, .bad]
    #expect(Set(tones.map(\.color)).count == tones.count)
    // Paused and unknown are both quiet: they share the secondary colour and differ by symbol.
    #expect(Answer.Tone.paused.color == Answer.Tone.unknown.color)
}
