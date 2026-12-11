import Foundation
import Testing
@testable import HelmrCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let config = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])

@Test func finishedJobDurations() {
    #expect(Phrase.duration(0) == "0s")
    #expect(Phrase.duration(45) == "45s")
    #expect(Phrase.duration(59.6) == "1m 00s")
    #expect(Phrase.duration(152) == "2m 32s")
    #expect(Phrase.duration(64) == "1m 04s")
    #expect(Phrase.duration(3840) == "1h 04m")
    #expect(Phrase.duration(-5) == "0s")
}

@Test func runningJobTimes() {
    #expect(Phrase.running(since: now.addingTimeInterval(-20), now: now) == "under a minute")
    #expect(Phrase.running(since: now.addingTimeInterval(-60), now: now) == "1 min")
    #expect(Phrase.running(since: now.addingTimeInterval(-150), now: now) == "2 min")
    #expect(Phrase.running(since: now.addingTimeInterval(-3840), now: now) == "1h 04m")
    #expect(Phrase.running(since: now.addingTimeInterval(30), now: now) == "under a minute") // a clock that moved
}

@Test func howLongAgo() {
    #expect(Phrase.ago(now.addingTimeInterval(-2), now: now) == "just now")
    #expect(Phrase.ago(now.addingTimeInterval(-20), now: now) == "20s ago")
    #expect(Phrase.ago(now.addingTimeInterval(-125), now: now) == "2 min ago")
    #expect(Phrase.ago(now.addingTimeInterval(-3 * 3600), now: now) == "3h ago")
    #expect(Phrase.ago(now.addingTimeInterval(-2 * 86_400), now: now) == "2d ago")
}

@Test func longErrorTextIsClipped() {
    #expect(Phrase.clip("one\n  two\t three") == "one two three")
    let long = String(repeating: "abcdefghij ", count: 60)
    let clipped = Phrase.clip(long, limit: 50)
    #expect(clipped.count == 50)
    #expect(clipped.hasSuffix("…"))
    #expect(Phrase.clip("short", limit: 50) == "short")
    #expect(Phrase.clip("") == "")
}

@Test func detailRowsForARunningRunner() {
    let status = RunnerStatus(
        config: config, state: .busy(job: "build"), checkedAt: now,
        details: RunnerDetails(pid: 4242, lastExitCode: nil, loaded: true,
                               remote: .runner(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: true)),
                               remoteCheckedAt: now.addingTimeInterval(-20)),
        runnerVersion: "2.338.2", processStartedAt: now.addingTimeInterval(-11_520))
    #expect(DetailRows.rows(for: status, now: now, formatTime: { _ in "14:42" }) == [
        DetailRow(label: "Process", value: "pid 4242 · up 3h 12m"),
        DetailRow(label: "Last exit", value: "never exited"),
        DetailRow(label: "GitHub says", value: "online · busy · 20s ago"),
        DetailRow(label: "Runner version", value: "2.338.2"),
    ])
}

@Test func detailRowsForABrokenRunner() {
    let attempts = [now.addingTimeInterval(-360), now.addingTimeInterval(-300), now]
    let status = RunnerStatus(
        config: config, state: .needsAttention("x"), checkedAt: now, attention: .credentialRejected,
        details: RunnerDetails(pid: nil, lastExitCode: 1, loaded: true, remote: .failed(.unauthorized),
                               remoteCheckedAt: now.addingTimeInterval(-40), repairAttempts: attempts))
    #expect(DetailRows.rows(for: status, now: now, formatTime: { _ in "14:42" }) == [
        DetailRow(label: "Process", value: "not running"),
        DetailRow(label: "Last exit", value: "code 1"),
        DetailRow(label: "GitHub says", value: GitHubError.unauthorized.explanation),
        DetailRow(label: "Tried", value: "3 times: 14:42, 14:42, 14:42"),
    ])
}

@Test func detailRowsCoverTheOtherGitHubAnswers() {
    func gitHubRow(_ remote: RemoteResult, checked: Date? = now.addingTimeInterval(-125), loaded: Bool = false) -> String? {
        let status = RunnerStatus(config: config, state: .offline, checkedAt: now,
                                  details: RunnerDetails(loaded: loaded, remote: remote, remoteCheckedAt: checked))
        return DetailRows.rows(for: status, now: now, formatTime: { _ in "" }).first { $0.label == "GitHub says" }?.value
    }
    #expect(gitHubRow(.runner(RemoteRunner(id: 1, name: "x", isOnline: false, busy: false))) == "offline · idle · 2 min ago")
    #expect(gitHubRow(.missing) == "no runner with this name · 2 min ago")
    #expect(gitHubRow(.notAsked, checked: nil) == "not asked yet")

    let unloaded = RunnerStatus(config: config, state: .stopped, checkedAt: now)
    let rows = DetailRows.rows(for: unloaded, now: now, formatTime: { _ in "" })
    #expect(rows.first == DetailRow(label: "Process", value: "not loaded"))
    #expect(!rows.contains { $0.label == "Runner version" || $0.label == "Tried" })

    let once = RunnerStatus(config: config, state: .registrationLost, checkedAt: now,
                            details: RunnerDetails(repairAttempts: [now]))
    #expect(DetailRows.rows(for: once, now: now, formatTime: { _ in "14:42" }).last
        == DetailRow(label: "Tried", value: "1 time: 14:42"))
}

@Test func notificationsForEvents() {
    let format: (Date) -> String = { $0 == now ? "14:43" : "14:41" }
    let repaired = EventText.notification(
        for: RunnerEvent(config: config, event: .reRegistered(lostAt: now.addingTimeInterval(-120), at: now)),
        formatTime: format)
    #expect(repaired?.title == "Helmr repaired widget")
    #expect(repaired?.body == "GitHub dropped this runner’s registration at 14:41. Helmr re-registered it at 14:43.")

    let failed = EventText.notification(
        for: RunnerEvent(config: config, event: .reRegistrationFailed("config.sh failed:\nline two")), formatTime: format)
    #expect(failed?.title == "widget needs you")
    #expect(failed?.body == "config.sh failed: line two")

    let wentPublic = EventText.notification(
        for: RunnerEvent(config: config, event: .repositoryBecamePublic), formatTime: format)
    #expect(wentPublic?.title == "Helmr stopped widget")
    #expect(wentPublic?.body == "The repository is now public, so Helmr stopped its runner.")

    #expect(EventText.notification(for: RunnerEvent(config: config, event: .sessionCreateRemoved), formatTime: format) == nil)
}

@Test func notificationWhenARunnerTurnsBad() {
    let answer = Answer(tone: .bad, headline: "No", reason: "The runner is not connected to GitHub.", fix: .start)
    let text = EventText.turnedBad(repo: "widget", answer: answer)
    #expect(text.title == "widget will not run jobs")
    #expect(text.body == "The runner is not connected to GitHub.")
    #expect(EventText.turnedBad(repo: "widget", answer: Answer(tone: .bad, headline: "No", reason: nil, fix: nil)).body == "No")
}

@Test func theLogRowAppearsOnlyWhenThereIsALogLine() {
    func rows(_ line: String?) -> [DetailRow] {
        let status = RunnerStatus(config: config, state: .online, checkedAt: now,
                                  details: RunnerDetails(loaded: true, logLine: line))
        return DetailRows.rows(for: status, now: now, formatTime: { _ in "" })
    }
    #expect(rows("Failed to connect").contains(DetailRow(label: "Log", value: "Failed to connect")))
    #expect(!rows(nil).contains { $0.label == "Log" })
}

@Test func aCleanedWorkFolderIsInHistoryButNotAnnounced() {
    let event = SupervisorEvent.workFolderCleaned(bytes: 5_100_000_000)
    #expect(EventText.notification(for: RunnerEvent(config: config, event: event), formatTime: { _ in "" }) == nil)
    #expect(Fleet.historyEntry(for: event, at: now)
        == HistoryEntry(date: now, kind: .repaired, text: "Cleaned the work folder (5.1 GB)"))
}
