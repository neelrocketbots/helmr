import Foundation
import Testing
@testable import HelmrCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private func context(job: JobLink? = nil, repairedAt: Date? = nil, ac: Bool = true,
                     battery: Bool = false) -> AnswerContext {
    AnswerContext(job: job, repairedAt: repairedAt, now: now, onACPower: ac,
                  keepsAwakeOnBattery: battery, formatTime: { _ in "14:43" })
}
private func answer(_ state: RunnerState, _ context: AnswerContext = context()) -> Answer {
    AnswerBuilder.answer(for: state, context: context)
}

@Test func healthyAnswers() {
    #expect(answer(.online) == Answer(tone: .good, headline: "Yes", reason: "Online and waiting for work.", fix: nil))

    let job = JobLink(name: "build and test", url: URL(string: "https://example.test/job")!, runNumber: 412, branch: "main")
    #expect(answer(.busy(job: "from log"), context(job: job))
        == Answer(tone: .working, headline: "Yes, one is running", reason: "build and test", fix: nil))
    #expect(answer(.busy(job: "from log")).reason == "from log")
    #expect(answer(.busy(job: nil)).reason == "A job is running.")

    #expect(answer(.connecting) == Answer(tone: .working, headline: "Yes, in a moment", reason: "The runner is starting.", fix: nil))
    #expect(answer(.updating).reason == "The runner is updating itself.")
}

@Test func aRecentRepairIsMentionedForAnHour() {
    let recent = answer(.online, context(repairedAt: now.addingTimeInterval(-3599)))
    #expect(recent == Answer(tone: .good, headline: "Yes",
                             reason: "Helmr re-registered this runner at 14:43. Nothing for you to do.",
                             fix: .showHistory))
    #expect(answer(.online, context(repairedAt: now.addingTimeInterval(-3600))).fix == nil)
}

@Test func onBatteryWithoutKeepAwake() {
    let onBattery = answer(.online, context(ac: false))
    #expect(onBattery.tone == .good)
    #expect(onBattery.headline == "Yes, while this Mac is awake")
    #expect(onBattery.fix == .keepAwakeOnBattery)
    #expect(answer(.online, context(ac: false, battery: true)).headline == "Yes")
}

@Test func problemAnswers() {
    #expect(answer(.registrationLost) == Answer(
        tone: .warning, headline: "Not yet, fixing it",
        reason: "GitHub removed this runner’s registration. Helmr is registering it again.", fix: nil))

    let rejected = answer(.needsAttention(GitHubError.unauthorized.explanation))
    #expect(rejected.tone == .bad && rejected.headline == "No")
    #expect(rejected.fix == .signInAgain)
    #expect(answer(.needsAttention("config.sh failed: x")).fix == .retry)
    #expect(answer(.needsAttention("config.sh failed: x")).reason == "config.sh failed: x")

    #expect(answer(.offline) == Answer(tone: .bad, headline: "No",
                                       reason: "The runner is not connected to GitHub.", fix: .start))
    #expect(answer(.stopped) == Answer(tone: .paused, headline: "No, paused",
                                       reason: "You paused this runner.", fix: .resume))
    #expect(answer(.unknown("GitHub cannot be reached: offline")) == Answer(
        tone: .unknown, headline: "Can’t tell", reason: "GitHub cannot be reached: offline", fix: .checkAgain))

    let blocked = answer(.blockedPublicRepo)
    #expect(blocked.tone == .bad && blocked.headline == "No, stopped for safety")
    #expect(blocked.fix == .explainPublicBlock)
}

@Test func everyToneHasItsOwnSymbol() {
    let tones: [Answer.Tone] = [.good, .working, .paused, .unknown, .warning, .bad]
    let symbols = Set(tones.map { Answer(tone: $0, headline: "", reason: nil, fix: nil).symbolName })
    #expect(symbols.count == tones.count)
}

@Test func overallAnswer() {
    let none = AnswerBuilder.overall([])
    #expect(none.headline == "No runners yet")
    #expect(none.tone == .unknown)

    let yes = answer(.online)
    let running = answer(.busy(job: "build"))
    let broken = answer(.needsAttention(GitHubError.unauthorized.explanation))

    #expect(AnswerBuilder.overall([("widget", yes)]) == yes) // one runner: its own answer
    let allGood = AnswerBuilder.overall([("widget", yes), ("gadget", running)])
    #expect(allGood.headline == "Yes, on both runners")
    #expect(allGood.tone == .working)
    #expect(AnswerBuilder.overall([("a", yes), ("b", yes), ("c", yes)]).headline == "Yes, on all 3 runners")

    let mixed = AnswerBuilder.overall([("widget", yes), ("site", broken), ("gadget", running)])
    #expect(mixed.headline == "On 2 of 3 runners")
    #expect(mixed.tone == .bad)
    #expect(mixed.reason == "site: \(GitHubError.unauthorized.explanation)")

    #expect(AnswerBuilder.overall([("a", broken), ("b", answer(.offline))]).headline == "No, on neither runner")
}

@Test func offlineOffersStartOnlyWhenNoProcessRuns() {
    var running = context()
    running.processRunning = true
    #expect(answer(.offline, running) == Answer(tone: .bad, headline: "No",
                                                reason: "The runner is not connected to GitHub.", fix: .checkAgain))
    #expect(answer(.offline).fix == .start) // nothing runs: Start Runner can help
    #expect(context().processRunning == false) // the default
}

@Test func offlineWhileThePollingListenerSaysGitHubIsBehind() {
    var polling = context()
    polling.processRunning = true
    polling.listenerPolling = true
    let hint = answer(.offline, polling)
    #expect(hint.tone == .bad && hint.headline == "No" && hint.fix == .checkAgain)
    #expect(hint.reason?.contains("restarting the runner won’t help") == true)

    // Without a process, the log's last word is stale: Start Runner is still the fix.
    var stale = context()
    stale.listenerPolling = true
    #expect(answer(.offline, stale).fix == .start)
    #expect(answer(.offline, stale).reason == "The runner is not connected to GitHub.")
}
