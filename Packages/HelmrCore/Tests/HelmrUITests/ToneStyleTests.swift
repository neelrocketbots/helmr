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

@Test func everyFixHasAButtonTitle() {
    let titles: [FixAction: String] = [
        .signInAgain: "Sign In to GitHub Again", .retry: "Try Again", .start: "Start Runner",
        .resume: "Resume", .keepAwakeOnBattery: "Keep Awake on Battery Too",
        .explainPublicBlock: "Why Helmr Does This", .checkAgain: "Check Again",
        .showHistory: "See What Happened", .startEngine(.dockerDesktop): "Start Docker Desktop",
        .startEngine(.appleContainer): "Start Apple container", .installEngine(.colima): "How to Install",
        .openForkSettings: "Open Settings on GitHub",
    ]
    for (fix, title) in titles { #expect(fix.title == title) }
    #expect(FixAction.signInAgain.isPrimary && FixAction.start.isPrimary && FixAction.resume.isPrimary)
    #expect(FixAction.startEngine(.colima).isPrimary)
    #expect(!FixAction.showHistory.isPrimary && !FixAction.explainPublicBlock.isPrimary)
    #expect(!FixAction.installEngine(.colima).isPrimary && !FixAction.openForkSettings.isPrimary)
}

@Test func runnerRowsSayWhatTheRunnerIsDoing() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let config = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])
    func runner(_ state: RunnerState, headline: String, startedAt: Date? = nil) -> AppModel.Runner {
        AppModel.Runner(
            status: RunnerStatus(config: config, state: state, jobStartedAt: startedAt, checkedAt: now),
            answer: Answer(tone: .good, headline: headline, reason: nil, fix: nil), history: [])
    }
    #expect(runner(.online, headline: "Yes").rowSubtitle(now: now) == "Yes · idle")
    #expect(runner(.busy(job: "build"), headline: "Yes, one is running", startedAt: now.addingTimeInterval(-150))
        .rowSubtitle(now: now) == "Running a job · 2 min")
    #expect(runner(.busy(job: nil), headline: "Yes, one is running").rowSubtitle(now: now) == "Running a job")
    #expect(runner(.stopped, headline: "No, paused").rowSubtitle(now: now) == "No, paused")
    #expect(runner(.registrationLost, headline: "Not yet, fixing it").rowSubtitle(now: now) == "Not yet, fixing it")
}

#if DEBUG
@MainActor @Test func anIsolatedRunnersRowSaysSo() {
    let runner = GalleryData.runner("site", .online, isolated: GalleryData.isolatedSite)
    #expect(runner.rowSubtitle(now: GalleryData.now) == "Yes · idle · isolated")
}
#endif

@Test func isolatedRunnersGetTheContainerLogAndHostRunnersTheOtherTwo() {
    let host = RunnerConfig(owner: "acme", repo: "w", runnerName: "Mac-w", labels: ["w"])
    let isolated = RunnerConfig(owner: "acme", repo: "w", runnerName: "Mac-w", labels: ["w"],
                                kind: .isolated(IsolatedSettings(engine: .colima)))
    #expect(LogLink.links(for: host) == [.runner, .service])
    #expect(LogLink.links(for: isolated) == [.container])
}
