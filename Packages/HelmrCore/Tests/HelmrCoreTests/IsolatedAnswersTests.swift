import Foundation
import Testing
@testable import HelmrCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let site = RunnerConfig(owner: "acme", repo: "site", runnerName: "Mac-site", labels: ["site"],
                                kind: .isolated(IsolatedSettings(engine: .colima)))

private func answer(_ state: RunnerState, attention: AttentionKind? = nil, isolated: IsolatedDetails? = nil,
                    ac: Bool = true) -> Answer {
    AnswerBuilder.answer(for: state, context: AnswerContext(
        job: nil, repairedAt: nil, now: now, onACPower: ac, keepsAwakeOnBattery: false, formatTime: { _ in "14:43" },
        attention: attention, isolated: isolated))
}

@Test func betweenJobsTheAnswerIsInAMoment() {
    #expect(answer(.preparing("Building the runner image. The first build takes a few minutes."))
        == Answer(tone: .working, headline: "Yes, in a moment",
                  reason: "Building the runner image. The first build takes a few minutes.", fix: nil))
    #expect(RemoteSchedule.interval(after: .preparing("x")) == 60)
    #expect(!RunnerState.preparing("x").isBusy)
}

@Test func anEngineProblemOffersItsOwnFix() {
    let colima = IsolatedDetails(engine: .colima, dockerContext: "colima")
    let notRunning = answer(.needsAttention("Colima is not running: exit status 1"), attention: .engineNotRunning, isolated: colima)
    #expect(notRunning == Answer(tone: .bad, headline: "No", reason: "Colima is not running: exit status 1",
                                 fix: .startEngine(.colima)))
    let missing = answer(.needsAttention("Colima is not installed on this Mac."), attention: .engineMissing, isolated: colima)
    #expect(missing.fix == .installEngine(.colima))
    #expect(answer(.needsAttention("x"), attention: .containerFailing, isolated: colima).fix == .retry)
}

@Test func aPublicRepositoryWithWeakForkApprovalIsYesWithAWarning() {
    let weak = answer(.online, isolated: IsolatedDetails(engine: .appleContainer, forkApproval: .firstTimeContributors))
    #expect(weak.tone == .good && weak.headline == "Yes")
    #expect(weak.reason == "Waiting for a job. This public repository runs workflows from some outside contributors’ forks without your approval. Require approval for all external contributors.")
    #expect(weak.fix == .openForkSettings)
    let unknown = answer(.online, isolated: IsolatedDetails(engine: .appleContainer, forkApproval: .unknown))
    #expect(unknown.reason?.contains("could not read") == true && unknown.fix == .openForkSettings)
    // Approval for everyone, or a private repository: the plain answer.
    #expect(answer(.online, isolated: IsolatedDetails(engine: .appleContainer, forkApproval: .allExternalContributors)).fix == nil)
    #expect(answer(.online, isolated: IsolatedDetails(engine: .appleContainer)).reason == "Online and waiting for work.")
}

@Test func anIsolatedRunnersDetailsShowItsEngineAndContainer() {
    let status = RunnerStatus(
        config: site, state: .online, checkedAt: now,
        details: RunnerDetails(remote: .missing, remoteCheckedAt: now.addingTimeInterval(-20),
                               isolated: IsolatedDetails(engine: .colima, dockerContext: "colima",
                                                         imageTag: "helmr-runner:2.338.2-da2fe84f2c45",
                                                         containerID: "helmr-acme-site-1a2b3c4d", containerExitCode: 0)),
        runnerVersion: "2.338.2")
    #expect(DetailRows.rows(for: status, now: now, formatTime: { _ in "" }) == [
        DetailRow(label: "Engine", value: "Colima · context colima"),
        DetailRow(label: "Container", value: "helmr-acme-site-1a2b3c4d"),
        DetailRow(label: "Last exit", value: "code 0"),
        DetailRow(label: "GitHub says", value: "not registered between jobs · 20s ago"),
        DetailRow(label: "Image", value: "helmr-runner:2.338.2-da2fe84f2c45"),
        DetailRow(label: "Runner version", value: "2.338.2"),
    ])
    let fresh = RunnerStatus(config: site, state: .preparing("x"), checkedAt: now,
                             details: RunnerDetails(isolated: IsolatedDetails(engine: .appleContainer)))
    #expect(DetailRows.rows(for: fresh, now: now, formatTime: { _ in "" }) == [
        DetailRow(label: "Engine", value: "Apple container"),
        DetailRow(label: "Container", value: "none right now"),
        DetailRow(label: "Last exit", value: "none yet"),
        DetailRow(label: "GitHub says", value: "not asked yet"),
    ])
}

@Test func aJobStoppedAtTheTimeLimitIsRecordedAndAnnounced() {
    let text = EventText.notification(for: RunnerEvent(config: site, event: .jobStoppedAtTimeLimit), formatTime: { _ in "" })
    #expect(text?.title == "Helmr stopped a job on site")
    #expect(text?.body == "It ran past GitHub’s 6-hour limit for a job, so Helmr stopped its container.")
    #expect(Fleet.historyEntry(for: .jobStoppedAtTimeLimit, at: now)
        == HistoryEntry(date: now, kind: .problem, text: "Stopped a job that ran past 6 hours"))
}

@Test func theForkWarningOutranksTheBatteryWarning() {
    let weak = IsolatedDetails(engine: .appleContainer, forkApproval: .firstTimeContributors)
    let both = answer(.online, isolated: weak, ac: false)
    #expect(both.reason?.contains("outside contributors") == true && both.fix == .openForkSettings)
    // With approval for everyone the battery warning is what remains.
    let battery = answer(.online, isolated: IsolatedDetails(engine: .appleContainer, forkApproval: .allExternalContributors), ac: false)
    #expect(battery.fix == .keepAwakeOnBattery)
}

@Test func aPassingProblemShowsInTheDetailsWithoutBecomingAttention() {
    let problem = "Helmr could not delete the unused runner image helmr-runner:old: engine busy"
    let status = RunnerStatus(
        config: site, state: .online, checkedAt: now,
        details: RunnerDetails(remote: .missing, remoteCheckedAt: now,
                               isolated: IsolatedDetails(engine: .colima, imageTag: "helmr-runner:new",
                                                         containerID: "c1", passingProblem: problem)))
    let rows = DetailRows.rows(for: status, now: now, formatTime: { _ in "14:43" })
    #expect(rows.first { $0.label == "Problem" }?.value == problem)
    let clean = RunnerStatus(config: site, state: .online, checkedAt: now,
                             details: RunnerDetails(isolated: IsolatedDetails(engine: .colima)))
    #expect(!DetailRows.rows(for: clean, now: now, formatTime: { _ in "" }).contains { $0.label == "Problem" })
}

@Test func aPassingProblemTheHeadlineAlreadyShowsIsNotRepeatedInTheDetails() {
    let problem = "GitHub still lists a runner named Mac-site from this Mac."
    let status = RunnerStatus(
        config: site, state: .unknown(problem), checkedAt: now,
        details: RunnerDetails(isolated: IsolatedDetails(engine: .colima, passingProblem: problem)))
    #expect(!DetailRows.rows(for: status, now: now, formatTime: { _ in "" }).contains { $0.label == "Problem" })
}

@Test func aRunnerWaitingForGitHubToGiveUpOnALostJobIsNotYetWithoutAFix() {
    let waiting = answer(.preparing(IsolatedSupervisor.lostJobWait),
                         isolated: IsolatedDetails(engine: .appleContainer, waitingForLostJob: true))
    #expect(waiting == Answer(tone: .working, headline: "Not yet", reason: IsolatedSupervisor.lostJobWait, fix: nil,
                              waitsForNow: true))
    #expect(IsolatedSupervisor.lostJobWait == "The last container stopped during a job. GitHub keeps the runner until it gives up on that job, usually within 10 minutes. Helmr starts a new container then.")
    #expect(Fleet.historyEntry(for: .containerStoppedDuringJob, at: now)
        == HistoryEntry(date: now, kind: .problem, text: "A container stopped during a job"))
    #expect(EventText.notification(for: RunnerEvent(config: site, event: .containerStoppedDuringJob), formatTime: { _ in "" }) == nil)
}

@Test func theMenuHeadlineDoesNotCountARunnerThatSaysNotYet() {
    let notYet = answer(.preparing(IsolatedSupervisor.lostJobWait),
                        isolated: IsolatedDetails(engine: .appleContainer, waitingForLostJob: true))
    let yes = answer(.online)
    let both = AnswerBuilder.overall([("widget", yes), ("site", notYet)])
    #expect(both.headline == "On 1 of 2 runners")
    #expect(both.reason == "site: \(IsolatedSupervisor.lostJobWait)")
    #expect(both.tone == .working) // not alarming
    #expect(AnswerBuilder.overall([("site", notYet), ("blog", notYet)]).headline == "No, on neither runner")
    // Another runner that is busy or between jobs still counts as running; the reason is the one that waits.
    let moment = answer(.preparing("Starting a fresh container."))
    let three = AnswerBuilder.overall([("widget", yes), ("blog", moment), ("site", notYet)])
    #expect(three.headline == "On 2 of 3 runners")
    #expect(three.reason == "site: \(IsolatedSupervisor.lostJobWait)")
    #expect(AnswerBuilder.overall([("widget", yes), ("blog", moment)]).headline == "Yes, on both runners")
}
