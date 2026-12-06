import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

private let listening = "[x INFO Terminal] WRITE LINE: 2026-11-29 00:30:01Z: Listening for Jobs\n"
private let started = "[x INFO Terminal] WRITE LINE: 2026-11-29 00:32:35Z: Running job: build and test\n"
private let completed = "[x INFO Terminal] WRITE LINE: 2026-11-29 00:33:34Z: Job build and test completed with result: Succeeded\n"
private let link = JobLink(name: "build and test", url: URL(string: "https://github.com/acme/widget/actions/runs/5/job/2")!,
                           runNumber: 412, branch: "main")

private final class FleetRig: @unchecked Sendable {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-fleet-\(UUID().uuidString)")
    let paths: HelmrPaths
    let service = FakeService()
    let registrar = FakeRegistrar()
    let clock = TestClock()
    let history: HistoryStore
    let widget = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])
    let gadget = RunnerConfig(owner: "acme", repo: "gadget", runnerName: "Mac-gadget", labels: ["gadget"])
    let widgetHub = FakeGitHub()
    let gadgetHub = FakeGitHub()

    init() {
        paths = HelmrPaths(home: home)
        history = HistoryStore(fileURL: paths.historyFile)
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    /// `widgetAPI` stands in for `widgetHub` when a test needs to control its timing.
    func fleet(watchEvents: Bool = false, widgetAPI: (any GitHubAPI)? = nil) -> Fleet {
        let hubs: [String: any GitHubAPI] = [widget.slug: widgetAPI ?? widgetHub, gadget.slug: gadgetHub]
        return Fleet(FleetEnvironment(
            paths: paths, service: service, registrar: registrar, history: history,
            makeGitHub: { hubs[$0.slug]! }, now: { [clock] in clock.date }, watchEvents: watchEvents))
    }

    func appendLog(_ text: String, for config: RunnerConfig) throws {
        let dir = paths.diagDir(config)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("Runner_20261129-003000-utc.log")
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }
}

/// Holds callers until it is opened, then lets everyone through.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var opened = false

    var waiting: Int { lock.withLock { waiters.count } }
    var isOpen: Bool { lock.withLock { opened } }

    func wait() async {
        await withCheckedContinuation { continuation in
            let passes = lock.withLock {
                if !opened { waiters.append(continuation) }
                return opened
            }
            if passes { continuation.resume() }
        }
    }

    func open() {
        let held = lock.withLock {
            opened = true
            defer { waiters = [] }
            return waiters
        }
        for waiter in held { waiter.resume() }
    }
}

/// A FakeGitHub whose `currentJob` waits at a gate, to hold a refresh in the middle.
private struct GatedGitHub: GitHubAPI {
    let base: FakeGitHub
    let gate: Gate

    func repoInfo() async throws -> RepoInfo { try await base.repoInfo() }
    func runner(named name: String) async throws -> RemoteRunner? { try await base.runner(named: name) }
    func registrationToken() async throws -> String { try await base.registrationToken() }
    func deleteRunner(id: Int) async throws { try await base.deleteRunner(id: id) }
    func currentJob(runnerName: String) async throws -> JobLink? {
        await gate.wait()
        return try await base.currentJob(runnerName: runnerName)
    }
    func queuedJobLabels() async throws -> [[String]] { try await base.queuedJobLabels() }
    func latestRunnerRelease() async throws -> RunnerRelease { try await base.latestRunnerRelease() }
    func latestLinuxRunnerRelease() async throws -> RunnerRelease { try await base.latestLinuxRunnerRelease() }
    func generateJITConfig(name: String, labels: [String]) async throws -> JITConfig {
        try await base.generateJITConfig(name: name, labels: labels)
    }
    func forkApprovalPolicy() async throws -> ForkApprovalPolicy { try await base.forkApprovalPolicy() }
}

/// Checks `condition` every 20 ms for up to `seconds`; returns whether it came true.
private func eventually(within seconds: Double = 2, _ condition: () async -> Bool) async throws -> Bool {
    for _ in 0..<Int(seconds * 50) {
        if await condition() { return true }
        try await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}

/// The pid of a process that has already exited and been reaped.
private func exitedPid() throws -> Int {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try process.run()
    process.waitUntilExit()
    return Int(process.processIdentifier)
}

@Test func reportsAStatusPerRunnerInTheOrderAdded() async {
    let rig = FleetRig()
    rig.gadgetHub.runnerResult = .success(RemoteRunner(id: 4, name: "Mac-gadget", isOnline: true, busy: true))
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    await fleet.add(rig.gadget, paused: false, watchQueue: false)
    await fleet.add(rig.widget, paused: false, watchQueue: false) // adding twice changes nothing
    await fleet.refreshAll()

    let statuses = await fleet.statuses()
    #expect(statuses.map(\.config) == [rig.widget, rig.gadget])
    #expect(statuses.map(\.state) == [.online, .busy(job: nil)])
}

@Test func aJobGetsItsLinkAndLandsInHistory() async throws {
    let rig = FleetRig()
    rig.widgetHub.currentJobResult = link
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    try rig.appendLog(listening, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel) // attaches to the log quietly

    #expect(await fleet.statuses().first?.jobStartedAt == nil)

    let startedAt = rig.clock.date
    try rig.appendLog(started, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel)
    #expect(await fleet.statuses().first?.job == link)
    #expect(await fleet.statuses().first?.jobStartedAt == startedAt)
    #expect(rig.widgetHub.currentJobCalls == 1)

    rig.clock.advance(59)
    try rig.appendLog(completed, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel)
    #expect(await fleet.statuses().first?.job == nil)
    #expect(await fleet.statuses().first?.jobStartedAt == nil)
    #expect(rig.history.entries(for: rig.widget.serviceLabel) == [
        HistoryEntry(date: rig.clock.date, kind: .jobSucceeded, text: "build and test succeeded", url: link.url,
                     duration: 59),
    ])
}

/// Helmr relaunched in the middle of a job: it cannot know when the job started, so it does not guess.
@Test func aJobAlreadyRunningWhenHelmrAttachesHasNoStartTime() async throws {
    let rig = FleetRig()
    rig.widgetHub.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: true))
    rig.widgetHub.currentJobResult = link
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    try rig.appendLog(listening + started, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel) // attaches quietly to a log with a job running

    let status = try #require(await fleet.statuses().first)
    #expect(status.state == .busy(job: "build and test"))
    #expect(status.job == link)
    #expect(status.jobStartedAt == nil)

    rig.clock.advance(30)
    rig.widgetHub.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    try rig.appendLog(completed, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel)
    let entry = try #require(rig.history.entries(for: rig.widget.serviceLabel).first)
    #expect(entry.kind == .jobSucceeded)
    #expect(entry.duration == nil)
    #expect(await fleet.statuses().first?.job == nil)
}

/// The listener restarted mid-job, so no completion line comes: the link and the start time go together.
@Test func aJobEndingWithoutACompletionLineClearsItsLinkAndStartTime() async throws {
    let rig = FleetRig()
    rig.widgetHub.currentJobResult = link
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    try rig.appendLog(listening, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel)
    try rig.appendLog(started, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel)
    #expect(await fleet.statuses().first?.jobStartedAt != nil)

    try rig.appendLog(listening, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel)
    let status = try #require(await fleet.statuses().first)
    #expect(status.job == nil)
    #expect(status.jobStartedAt == nil)
    #expect(rig.history.entries(for: rig.widget.serviceLabel).isEmpty)
}

@Test func aFailedJobIsRecordedAsFailed() async throws {
    let rig = FleetRig()
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    try rig.appendLog(listening, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel)
    try rig.appendLog(started + completed.replacingOccurrences(of: "Succeeded", with: "Failed"), for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel)
    let entry = try #require(rig.history.entries(for: rig.widget.serviceLabel).first)
    #expect(entry.kind == .jobFailed)
    #expect(entry.text == "build and test failed")
}

@Test func aRepairIsRecordedAndAnnouncedToSubscribers() async {
    let rig = FleetRig()
    rig.widgetHub.runnerResult = .success(nil) // GitHub dropped the registration
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    let updates = fleet.updates()

    await fleet.refresh(rig.widget.serviceLabel)

    var iterator = updates.makeAsyncIterator()
    let update = await iterator.next()
    #expect(update?.events == [RunnerEvent(config: rig.widget, event: .reRegistered(lostAt: rig.clock.date, at: rig.clock.date))])
    #expect(update?.statuses.first?.state == .connecting)
    #expect(rig.registrar.configureCalls == 1)
    let entry = rig.history.entries(for: rig.widget.serviceLabel).first
    #expect(entry?.kind == .repaired)
    #expect(entry?.text == "Re-registered by Helmr")
}

@Test func everySubscriberIsSubscribedWhenUpdatesReturns() async {
    let rig = FleetRig()
    rig.widgetHub.runnerResult = .success(nil)
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    let first = fleet.updates()
    let second = fleet.updates()
    await fleet.refresh(rig.widget.serviceLabel) // publishes straight after both calls returned
    var one = first.makeAsyncIterator()
    var two = second.makeAsyncIterator()
    #expect(await one.next()?.events.isEmpty == false)
    #expect(await two.next()?.events.isEmpty == false)
}

@Test func aRequestedReRegistrationIsRecordedAndAnnounced() async {
    let rig = FleetRig()
    rig.widgetHub.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false))
    rig.registrar.configured = true
    rig.registrar.agentID = 9 // the runner GitHub lists is the one this folder registered
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    let updates = fleet.updates()

    await fleet.reRegister(rig.widget.serviceLabel)
    #expect(rig.widgetHub.deleted == [9])

    var iterator = updates.makeAsyncIterator()
    let update = await iterator.next()
    #expect(update?.events == [RunnerEvent(config: rig.widget, event: .reRegistered(lostAt: rig.clock.date, at: rig.clock.date))])
    #expect(update?.statuses.first?.state == .connecting)
    #expect(rig.registrar.configureCalls == 1)
    #expect(rig.history.entries(for: rig.widget.serviceLabel).first?.text == "Re-registered by Helmr")
}

@Test func theIntervalIsShortOnlyWhenSomethingIsWrong() {
    #expect(Fleet.interval(for: []) == 300)
    #expect(Fleet.interval(for: [.online, .busy(job: nil), .stopped]) == 300)
    #expect(Fleet.interval(for: [.online, .registrationLost]) == 60)
    #expect(Fleet.interval(for: [.connecting]) == 60)
    #expect(Fleet.interval(for: [.unknown("x"), .online]) == 60)
}

@Test func pauseResumeAndRemove() async throws {
    let rig = FleetRig()
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    await fleet.add(rig.gadget, paused: false, watchQueue: false)
    await fleet.refreshAll()

    try await fleet.pause(rig.widget.serviceLabel)
    #expect(await fleet.statuses().first?.state == .stopped)
    try await fleet.resume(rig.widget.serviceLabel)
    #expect(await fleet.statuses().first?.state != .stopped)

    rig.history.append(HistoryEntry(date: rig.clock.date, kind: .repaired, text: "x"), for: rig.widget.serviceLabel)
    rig.registrar.configured = true
    rig.registrar.agentID = 9 // the runner GitHub lists is the one this folder registered
    #expect(try await fleet.remove(rig.widget.serviceLabel, deleteFolder: false) == .deregistered)
    #expect(await fleet.statuses().map(\.config) == [rig.gadget])
    #expect(rig.widgetHub.deleted == [9])
    #expect(rig.history.entries(for: rig.widget.serviceLabel).isEmpty)
}

@Test func anUnknownLabelIsIgnored() async throws {
    let fleet = FleetRig().fleet()
    await fleet.refresh("nope")
    try await fleet.pause("nope")
    #expect(try await fleet.remove("nope", deleteFolder: true) == nil)
    #expect(await fleet.statuses().isEmpty)
}

/// Real file events: appending a job line to the log refreshes the runner by itself.
@Test func aLogChangeRefreshesTheRunnerByItself() async throws {
    let rig = FleetRig()
    rig.widgetHub.currentJobResult = link
    // A live pid, so a process exit cannot be what refreshes the runner here.
    rig.service.current = ServiceStatus(loaded: true, pid: Int(ProcessInfo.processInfo.processIdentifier))
    let fleet = rig.fleet(watchEvents: true)
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    try rig.appendLog(listening, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel) // attaches and arms the watchers

    try rig.appendLog(started, for: rig.widget)
    var seen = false
    for _ in 0..<80 where !seen {
        try await Task.sleep(for: .milliseconds(50))
        seen = await fleet.statuses().first?.job == link
    }
    #expect(seen)
}

/// A `WRITE ERROR:` line carries no event, yet Details must show it without waiting for a timed check.
@Test func aLogErrorReachesDetailsByItself() async throws {
    let rig = FleetRig()
    rig.service.current = ServiceStatus(loaded: true, pid: Int(ProcessInfo.processInfo.processIdentifier))
    let fleet = rig.fleet(watchEvents: true)
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    try rig.appendLog(listening, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel) // attaches and arms the watchers

    try rig.appendLog("[2026-11-29 01:00:00Z ERR  Terminal] WRITE ERROR: Failed to connect\n", for: rig.widget)
    var seen = false
    for _ in 0..<80 where !seen {
        try await Task.sleep(for: .milliseconds(50))
        seen = await fleet.statuses().first?.details.logLine == "Failed to connect"
    }
    #expect(seen)
}

/// A service pid that names no live process makes the exit watcher fire at once. The fleet
/// refreshes for that exit once and does not re-arm the watcher for the same pid again.
@Test func aDeadServicePidDoesNotCauseARefreshStorm() async throws {
    let rig = FleetRig()
    rig.service.current = ServiceStatus(loaded: true, pid: try exitedPid())
    let fleet = rig.fleet(watchEvents: true)
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    try rig.appendLog(listening, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel) // arms the watchers; the exit fires at once

    try await Task.sleep(for: .seconds(1))
    let settled = rig.service.repairChecks
    try await Task.sleep(for: .seconds(1))
    #expect(settled == 2) // the refresh by hand, then one for the exit
    #expect(rig.service.repairChecks == settled)
}

/// The one timer: it checks every runner when it starts and stops as soon as its task is cancelled.
@Test func runChecksEveryRunnerAndStopsWhenCancelled() async throws {
    let rig = FleetRig()
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    await fleet.add(rig.gadget, paused: false, watchQueue: false)
    let finished = Gate()
    let timer = Task {
        await fleet.run()
        finished.open()
    }

    #expect(try await eventually { await fleet.sleepingFor == 300 }) // both healthy: the long wait
    #expect(rig.service.repairChecks == 2)
    #expect(rig.widgetHub.runnerCalls == 1)
    #expect(rig.gadgetHub.runnerCalls == 1)

    timer.cancel()
    #expect(try await eventually { finished.isOpen }) // well before the 300 seconds are up
}

/// A runner turning unhealthy wakes the timer, instead of it sleeping out the healthy interval.
@Test func aRunnerTurningUnhealthyWakesTheTimer() async throws {
    let rig = FleetRig()
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    await fleet.add(rig.gadget, paused: false, watchQueue: false)
    let timer = Task { await fleet.run() }
    defer { timer.cancel() }
    #expect(try await eventually { await fleet.sleepingFor == 300 })

    rig.widgetHub.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false))
    await fleet.refresh(rig.widget.serviceLabel, forceRemote: true)
    #expect(await fleet.statuses().first?.state == .connecting)

    // Woken early, the timer checks both runners again, then sleeps the short interval.
    #expect(try await eventually { await fleet.sleepingFor == 60 })
    #expect(rig.service.repairChecks == 5) // 2 at start, 1 by hand, 2 after waking
}

/// Two refreshes of one runner overlap: the later one's answer must be the one that stays.
@Test func anOlderRefreshCannotOverwriteANewerStatus() async throws {
    let rig = FleetRig()
    let gate = Gate()
    rig.widgetHub.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: true))
    let fleet = rig.fleet(widgetAPI: GatedGitHub(base: rig.widgetHub, gate: gate))
    await fleet.add(rig.widget, paused: false, watchQueue: false)

    // The first refresh sees a busy runner and waits at the gate asking GitHub for the job.
    let first = Task { await fleet.refresh(rig.widget.serviceLabel) }
    #expect(try await eventually { gate.waiting == 1 })

    // The job ends; a second refresh comes in while the first still waits.
    rig.widgetHub.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    let second = Task { await fleet.refresh(rig.widget.serviceLabel, forceRemote: true) }
    try await Task.sleep(for: .milliseconds(200)) // room for the second to finish, if it does not wait its turn

    gate.open()
    await first.value
    await second.value
    #expect(rig.service.repairChecks == 2)
    #expect(await fleet.statuses().first?.state == .online)
}

// MARK: - A dead runner is not reported healthy for five minutes (final review I3)

private let deleted = "[2026-11-29 00:40:00Z ERR  Runner] The runner registration has been deleted from the server, please re-configure.\n"

/// The runner's process exits: Helmr asks GitHub at once instead of at the next timed check.
@Test func aProcessExitAsksGitHubAtOnce() async throws {
    let rig = FleetRig()
    rig.service.current = ServiceStatus(loaded: true, pid: try exitedPid())
    let fleet = rig.fleet(watchEvents: true)
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    try rig.appendLog(listening, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel) // asks GitHub, arms the watchers; the exit fires at once

    #expect(try await eventually { rig.widgetHub.runnerCalls == 2 }) // no time passed, yet GitHub is asked
}

/// A newly seen "registration deleted" line asks GitHub at once, and GitHub's answer starts the repair.
@Test func aRegistrationDeletedLineAsksGitHubAtOnce() async throws {
    let rig = FleetRig()
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    try rig.appendLog(listening, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel)
    #expect(rig.widgetHub.runnerCalls == 1)

    rig.clock.advance(5)
    rig.widgetHub.runnerResult = .success(nil)
    try rig.appendLog(deleted, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel) // as a log change does: not forced by the caller
    #expect(rig.widgetHub.runnerCalls == 2)
    #expect(rig.registrar.configureCalls == 1)
    #expect(await fleet.statuses().first?.state == .connecting)
}
