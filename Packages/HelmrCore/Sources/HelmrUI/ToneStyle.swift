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

public extension FixAction {
    /// The label of the one button an answer may show.
    var title: String {
        switch self {
        case .signInAgain: "Sign In to GitHub Again"
        case .retry: "Try Again"
        case .start: "Start Runner"
        case .resume: "Resume"
        case .keepAwakeOnBattery: "Keep Awake on Battery Too"
        case .explainPublicBlock: "Why Helmr Does This"
        case .checkAgain: "Check Again"
        case .showHistory: "See What Happened"
        case .startEngine(let engine): "Start \(engine.displayName)"
        case .installEngine: "How to Install"
        case .openForkSettings: "Open Settings on GitHub"
        }
    }

    /// Fixes that solve the problem are prominent; the ones that only explain are plain.
    var isPrimary: Bool {
        switch self {
        case .signInAgain, .retry, .start, .resume, .checkAgain, .startEngine: true
        case .keepAwakeOnBattery, .explainPublicBlock, .showHistory, .installEngine, .openForkSettings: false
        }
    }
}

public extension AppModel.Runner {
    /// The second line of a runner's row in the list.
    func rowSubtitle(now: Date) -> String {
        switch status.state {
        case .busy:
            guard let startedAt = status.jobStartedAt else { return "Running a job" }
            return "Running a job · \(Phrase.running(since: startedAt, now: now))"
        case .online:
            return status.config.isolated == nil ? "\(answer.headline) · idle" : "\(answer.headline) · idle · isolated"
        default:
            return answer.headline
        }
    }
}
