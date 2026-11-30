import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

private struct Rig {
    let github = FakeGitHub()
    let service = FakeService()
    let registrar = FakeRegistrar()
    let clock = TestClock()
    let log = LogBox()
    let config = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])

    final class LogBox: @unchecked Sendable { var snapshot = LogSnapshot.empty }

    func supervisor(userStopped: Bool = false, watchQueue: Bool = false) -> Supervisor {
        Supervisor(config: config, paths: HelmrPaths(home: URL(fileURLWithPath: "/h")),
                   github: github, service: service, registrar: registrar,
                   userStopped: userStopped, watchQueue: watchQueue,
                   readLog: { [log] _ in log.snapshot }, now: { [clock] in clock.date })
    }
}

@Test func anOnlineRunnerIsReportedOnline() async {
    let rig = Rig()
    let snapshot = await rig.supervisor().tick()
    #expect(snapshot.state == .online)
    #expect(snapshot.events.isEmpty)
    #expect(rig.registrar.configureCalls == 0)
}

@Test func aHealthyRunnerIsCheckedEveryFiveMinutes() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await supervisor.tick()
    rig.clock.advance(299)
    _ = await supervisor.tick()
    #expect(rig.github.runnerCalls == 1)
    rig.clock.advance(1)
    _ = await supervisor.tick()
    #expect(rig.github.runnerCalls == 2)
    _ = await supervisor.tick(forceRemote: true)
    #expect(rig.github.runnerCalls == 3)
}

@Test func anUnhealthyRunnerIsCheckedEveryMinute() async {
    let rig = Rig()
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false))
    let supervisor = rig.supervisor()
    #expect(await supervisor.tick().state == .connecting)
    rig.clock.advance(59)
    _ = await supervisor.tick()
    #expect(rig.github.runnerCalls == 1)
    rig.clock.advance(1)
    _ = await supervisor.tick()
    #expect(rig.github.runnerCalls == 2)
}

@Test func aJobStartingOrEndingInTheLogAsksGitHubAtOnce() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await supervisor.tick()
    rig.clock.advance(5)
    rig.log.snapshot = LogSnapshot(currentJob: "build")
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: true))
    #expect(await supervisor.tick().state == .busy(job: "build"))
    #expect(rig.github.runnerCalls == 2)

    rig.clock.advance(5)
    rig.log.snapshot = .empty
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    #expect(await supervisor.tick().state == .online)
    #expect(rig.github.runnerCalls == 3)
}

@Test func aMissingRunnerIsReRegisteredAndReported() async {
    let rig = Rig()
    rig.github.runnerResult = .success(nil)
    let lostAt = rig.clock.date
    let snapshot = await rig.supervisor().tick()

    #expect(rig.registrar.clearCalls == 1)
    #expect(rig.registrar.configureCalls == 1)
    #expect(rig.service.calls == ["unload", "install", "load"])
    #expect(snapshot.events == [.reRegistered(lostAt: lostAt, at: lostAt)])
    #expect(snapshot.state == .connecting)
}

@Test func theLogLineAloneOnlyTriggersAFreshQuestion() async {
    let rig = Rig()
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false))
    rig.log.snapshot = LogSnapshot(registrationDeleted: true)
    let supervisor = rig.supervisor()

    #expect(await supervisor.tick().state == .registrationLost)
    #expect(rig.registrar.configureCalls == 0)

    rig.clock.advance(15) // well inside the minute, yet GitHub is asked again
    rig.github.runnerResult = .success(nil)
    _ = await supervisor.tick()
    #expect(rig.github.runnerCalls == 2)
    #expect(rig.registrar.configureCalls == 1)
}

@Test func networkFailureNeverReRegisters() async {
    let rig = Rig()
    rig.github.repo = .failure(.transport("The Internet connection appears to be offline."))
    rig.log.snapshot = LogSnapshot(registrationDeleted: true)
    let snapshot = await rig.supervisor().tick()

    #expect(snapshot.state == .unknown(GitHubError.transport("The Internet connection appears to be offline.").explanation))
    #expect(rig.registrar.configureCalls == 0)
    #expect(rig.registrar.clearCalls == 0)
    #expect(rig.service.calls.isEmpty)
}

@Test func rejectedTokenEndsInNeedsAttention() async {
    let rig = Rig()
    rig.github.runnerResult = .success(nil)
    rig.github.tokenResult = .failure(.unauthorized)
    let supervisor = rig.supervisor()
    var events: [SupervisorEvent] = []

    var snapshot = await supervisor.tick() // attempt 1, at once
    events += snapshot.events
    #expect(snapshot.state == .registrationLost)
    #expect(rig.github.tokenCalls == 1)

    rig.clock.advance(59)
    events += await supervisor.tick().events // too early for attempt 2
    #expect(rig.github.tokenCalls == 1)

    rig.clock.advance(1)
    events += await supervisor.tick().events // attempt 2, one minute after the first
    #expect(rig.github.tokenCalls == 2)

    rig.clock.advance(300)
    snapshot = await supervisor.tick() // attempt 3, five minutes after the second
    events += snapshot.events
    #expect(rig.github.tokenCalls == 3)
    #expect(snapshot.state == .needsAttention(GitHubError.unauthorized.explanation))
    #expect(GitHubError.unauthorized.explanation == "GitHub rejected Helmr's sign-in. Sign in again.")

    rig.clock.advance(3600)
    snapshot = await supervisor.tick() // no fourth attempt
    events += snapshot.events
    #expect(rig.github.tokenCalls == 3)
    #expect(snapshot.state == .needsAttention(GitHubError.unauthorized.explanation))
    #expect(events == [.reRegistrationFailed(GitHubError.unauthorized.explanation)])
}

@Test func reRegisterNowClearsNeedsAttentionAndTriesAgain() async {
    let rig = Rig()
    rig.github.runnerResult = .success(nil)
    rig.github.tokenResult = .failure(.unauthorized)
    let supervisor = rig.supervisor()
    for delay in [0.0, 60, 300] {
        rig.clock.advance(delay)
        _ = await supervisor.tick()
    }
    rig.github.tokenResult = .success("REG") // the user replaced the token
    let snapshot = await supervisor.reRegisterNow()
    #expect(rig.registrar.configureCalls == 1)
    #expect(snapshot.state == .connecting)
    #expect(snapshot.events.contains { if case .reRegistered = $0 { true } else { false } })
}

@Test func reRegisterNowRefusesAPlistThatNamesAnotherFolder() async throws {
    let rig = Rig()
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-rereg-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    let paths = HelmrPaths(home: home)
    let plistURL = paths.plistURL(rig.config)
    try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let foreign: [String: Any] = ["Label": rig.config.serviceLabel, "WorkingDirectory": "/Users/someone/actions-runner"]
    try PropertyListSerialization.data(fromPropertyList: foreign, format: .xml, options: 0).write(to: plistURL)
    rig.github.runnerResult = .success(nil)
    let supervisor = Supervisor(config: rig.config, paths: paths, github: rig.github, service: rig.service,
                                registrar: rig.registrar, userStopped: false, watchQueue: false,
                                readLog: { [log = rig.log] _ in log.snapshot }, now: { [clock = rig.clock] in clock.date })
    let snapshot = await supervisor.reRegisterNow()
    #expect(snapshot.attention == .repairFailed)
    #expect(snapshot.state == .needsAttention(
        "Helmr left a launch agent alone because it belongs to another folder: /Users/someone/actions-runner."))
    #expect(rig.registrar.configureCalls == 0)
    #expect(!rig.service.calls.contains("install"))
    #expect(!rig.service.calls.contains("unload"))
}

/// Three re-registrations refused because GitHub rejected the credential.
private func stuckOnARejectedCredential(_ rig: Rig, _ supervisor: Supervisor) async -> Snapshot {
    rig.github.runnerResult = .success(nil)
    rig.github.tokenResult = .failure(.unauthorized)
    var snapshot = await supervisor.tick()
    for delay in [60.0, 300] {
        rig.clock.advance(delay)
        snapshot = await supervisor.tick()
    }
    return snapshot
}

@Test func aNewCredentialLetsARejectedRepairTryAgain() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    #expect(await stuckOnARejectedCredential(rig, supervisor).attention == .credentialRejected)
    rig.clock.advance(3600)
    _ = await supervisor.tick()
    #expect(rig.github.tokenCalls == 3) // stuck: it never tries again by itself

    rig.github.tokenResult = .success("REG") // the user signed in again
    await supervisor.credentialChanged()
    let snapshot = await supervisor.tick()
    #expect(rig.github.tokenCalls == 4)
    #expect(rig.registrar.configureCalls == 1)
    #expect(snapshot.state == .connecting)
    #expect(snapshot.attention == nil)
}

@Test func aNewCredentialLeavesOtherFailuresAlone() async {
    let rig = Rig()
    rig.github.runnerResult = .success(nil)
    rig.registrar.configureError = RegistrarError.configFailed("boom")
    let supervisor = rig.supervisor()
    _ = await supervisor.tick()
    for delay in [60.0, 300] {
        rig.clock.advance(delay)
        _ = await supervisor.tick()
    }
    await supervisor.credentialChanged()
    let snapshot = await supervisor.tick(forceRemote: true)
    #expect(rig.registrar.configureCalls == 3) // no fourth attempt
    #expect(snapshot.attention == .repairFailed)
}

@Test func aNewCredentialNeverRestartsAPausedOrRemovedRunner() async throws {
    let rig = Rig()
    let paused = rig.supervisor()
    _ = await stuckOnARejectedCredential(rig, paused)
    try await paused.stop()
    rig.github.tokenResult = .success("REG")
    rig.service.calls = []
    await paused.credentialChanged()
    #expect(await paused.tick(forceRemote: true).state == .stopped)
    #expect(rig.registrar.configureCalls == 0)
    #expect(!rig.service.calls.contains("load"))

    let other = Rig()
    let removed = other.supervisor()
    _ = await stuckOnARejectedCredential(other, removed)
    _ = try await removed.remove(deleteFolder: false)
    other.github.tokenResult = .success("REG")
    other.service.calls = []
    await removed.credentialChanged()
    #expect(await removed.tick(forceRemote: true).state == .stopped)
    #expect(other.registrar.configureCalls == 0)
    #expect(!other.service.calls.contains("load"))
}

@Test func overlappingTicksConfigureOnce() async throws {
    let rig = Rig()
    rig.github.runnerResult = .success(nil)
    rig.registrar.configureDelay = .milliseconds(300)
    let supervisor = rig.supervisor()

    async let first = supervisor.tick()
    try await Task.sleep(for: .milliseconds(100))
    _ = await supervisor.tick()            // lands while the first is inside config.sh
    _ = await supervisor.reRegisterNow()   // and an impatient click
    _ = await first
    #expect(rig.registrar.configureCalls == 1)
}

@Test func aPublicRepositoryStopsTheRunnerAndStaysBlocked() async throws {
    let rig = Rig()
    rig.github.repo = .success(RepoInfo(isPrivate: false))
    let supervisor = rig.supervisor()

    let first = await supervisor.tick()
    #expect(first.state == .blockedPublicRepo)
    #expect(first.events == [.repositoryBecamePublic])
    #expect(rig.service.current == .notLoaded)

    rig.clock.advance(60)
    #expect(await supervisor.tick().events.isEmpty) // told once

    try await supervisor.start()
    #expect(rig.service.current == .notLoaded) // Start does nothing while it is public
    #expect(rig.registrar.configureCalls == 0)
}

@Test func sessionCreateIsRemovedAndTheAgentReloadedWhenIdle() async {
    let rig = Rig()
    rig.service.sessionCreatePresent = true
    let snapshot = await rig.supervisor().tick()
    #expect(snapshot.events == [.sessionCreateRemoved])
    #expect(rig.service.calls == ["unload", "load"])
}

@Test func theReloadWaitsForARunningJob() async {
    let rig = Rig()
    rig.service.sessionCreatePresent = true
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: true))
    let supervisor = rig.supervisor()
    #expect(await supervisor.tick().state == .busy(job: nil))
    #expect(rig.service.calls.isEmpty)

    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    rig.clock.advance(300)
    _ = await supervisor.tick()
    #expect(rig.service.calls == ["unload", "load"])
}

/// The reload owed after a repair waits for a job. If the plist on disk meanwhile names another
/// folder, that agent is not Helmr's, so it is neither unloaded nor loaded.
@Test func theOwedReloadLeavesAPlistThatNamesAnotherFolder() async throws {
    let rig = Rig()
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-reload-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    let paths = HelmrPaths(home: home)
    let supervisor = Supervisor(config: rig.config, paths: paths, github: rig.github, service: rig.service,
                                registrar: rig.registrar, userStopped: false, watchQueue: false,
                                readLog: { [log = rig.log] _ in log.snapshot }, now: { [clock = rig.clock] in clock.date })
    rig.service.sessionCreatePresent = true
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: true))
    #expect(await supervisor.tick().state == .busy(job: nil))
    #expect(rig.service.calls.isEmpty) // the reload is owed

    let plistURL = paths.plistURL(rig.config)
    try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let foreign: [String: Any] = ["Label": rig.config.serviceLabel, "WorkingDirectory": "/Users/someone/actions-runner"]
    try PropertyListSerialization.data(fromPropertyList: foreign, format: .xml, options: 0).write(to: plistURL)
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    rig.clock.advance(300)
    _ = await supervisor.tick()
    rig.clock.advance(300)
    _ = await supervisor.tick()
    #expect(!rig.service.calls.contains("unload"))
    #expect(!rig.service.calls.contains("load"))
}

@Test func aStoppedRunnerIsNeverReRegistered() async throws {
    let rig = Rig()
    let supervisor = rig.supervisor()
    try await supervisor.stop()
    rig.github.runnerResult = .success(nil)
    #expect(await supervisor.tick(forceRemote: true).state == .stopped)
    #expect(rig.registrar.configureCalls == 0)

    try await supervisor.start() // starting again repairs the lost registration
    _ = await supervisor.tick()
    #expect(rig.registrar.configureCalls == 1)
}

@Test func countsQueuedJobsOnlyWhenAsked() async {
    let rig = Rig()
    rig.github.queued = [["self-hosted", "widget"], ["ubuntu-latest"]]
    #expect(await rig.supervisor(watchQueue: false).tick().queuedMatchingJobs == 0)
    #expect(await rig.supervisor(watchQueue: true).tick().queuedMatchingJobs == 1)
}

@Test func removeDeregistersAndReportsWhetherGitHubConfirmed() async throws {
    let rig = Rig()
    rig.registrar.configured = true
    rig.registrar.agentID = 9 // the runner GitHub lists is the one this folder registered
    #expect(try await rig.supervisor().remove(deleteFolder: false) == .deregistered)
    #expect(rig.github.deleted == [9])
    #expect(rig.service.calls == ["uninstall"])
    #expect(rig.registrar.clearCalls == 1)

    let offline = Rig()
    offline.registrar.configured = true
    offline.registrar.agentID = 9 // provably Helmr's: only the failure keeps GitHub from being told
    offline.github.runnerResult = .failure(.transport("offline"))
    #expect(try await offline.supervisor().remove(deleteFolder: false) == .notTold)
    #expect(offline.registrar.clearCalls == 1) // local removal still happens
}

// MARK: - Paused and removed runners stay inert (fix round 1)

private final class Box<Value>: @unchecked Sendable { var value: Value? }

/// Waits, up to about two seconds, until `condition` holds.
private func until(_ condition: () async -> Bool) async {
    for _ in 0..<2000 {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(1))
    }
}

@Test func aStopDuringReRegistrationLeavesTheRunnerStopped() async {
    let rig = Rig()
    rig.github.runnerResult = .success(nil)
    let supervisor = rig.supervisor()
    rig.registrar.duringConfigure = { try? await supervisor.stop() }

    let snapshot = await supervisor.tick()
    #expect(rig.service.calls == ["unload", "uninstall"]) // the repair's unload, then Stop's uninstall
    #expect(rig.service.current == .notLoaded)
    #expect(snapshot.state == .stopped)
    #expect(snapshot.events.isEmpty)

    rig.clock.advance(3600)
    _ = await supervisor.tick(forceRemote: true)
    #expect(rig.registrar.configureCalls == 1)
    #expect(!rig.service.calls.contains("load"))
}

@Test func aRemoveDuringReRegistrationLeavesNothingBehind() async throws {
    let rig = Rig()
    rig.github.runnerResult = .success(nil)
    rig.registrar.nextAgentID = 12
    let supervisor = rig.supervisor()
    let removal = Box<Task<GitHubRemoval, any Error>>()
    rig.registrar.duringConfigure = { [github = rig.github, service = rig.service] in
        removal.value = Task { try await supervisor.remove(deleteFolder: false) }
        await until { service.calls.contains("uninstall") }
        // config.sh finishes: GitHub now lists a fresh registration, and `.runner` records it.
        github.runnerResult = .success(RemoteRunner(id: 12, name: "Mac-widget", isOnline: false, busy: false))
    }

    _ = await supervisor.tick()
    #expect(try await removal.value?.value == .deregistered)
    #expect(rig.service.calls == ["unload", "uninstall"]) // no install, no load after Remove
    #expect(rig.github.deleted == [12]) // the registration config.sh just made is deleted too
    #expect(rig.registrar.clearCalls == 2)
}

@Test func aRemovedRunnerStaysRemoved() async throws {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = try await supervisor.remove(deleteFolder: false)
    rig.github.runnerResult = .success(nil)

    rig.clock.advance(3600)
    let snapshot = await supervisor.tick(forceRemote: true)
    _ = await supervisor.reRegisterNow()
    try await supervisor.start()
    _ = await supervisor.tick(forceRemote: true)

    #expect(snapshot.state == .stopped)
    #expect(rig.registrar.configureCalls == 0)
    #expect(rig.service.calls == ["uninstall"])
}

// MARK: - Events are delivered once (fix round 1)

@Test func anOverlappingTickGetsNoEventsTwice() async {
    let rig = Rig()
    rig.service.sessionCreatePresent = true
    let supervisor = rig.supervisor()
    #expect(await supervisor.tick().events == [.sessionCreateRemoved])

    rig.github.runnerResult = .success(nil)
    let overlapping = Box<Snapshot>()
    rig.registrar.duringConfigure = { overlapping.value = await supervisor.tick() }
    let repairing = await supervisor.tick(forceRemote: true)

    #expect(overlapping.value?.events == [])
    #expect(repairing.events.count == 1)
    #expect(repairing.events.first.map { if case .reRegistered = $0 { true } else { false } } == true)
}

// MARK: - Re-register Now asks GitHub first (fix round 1)

@Test func reRegisterNowIsRefusedWhenGitHubCannotBeReached() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await supervisor.tick()
    rig.github.runnerResult = .failure(.transport("offline"))

    let snapshot = await supervisor.reRegisterNow()
    #expect(snapshot.state == .unknown(GitHubError.transport("offline").explanation))
    #expect(rig.service.calls.isEmpty)
    #expect(rig.registrar.clearCalls == 0)
    #expect(rig.github.tokenCalls == 0)

    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    rig.clock.advance(60)
    _ = await supervisor.tick() // the refused request does not fire later
    #expect(rig.registrar.configureCalls == 0)
}

@Test func reRegisterNowIsRefusedForAPublicRepository() async {
    let rig = Rig()
    rig.github.repo = .success(RepoInfo(isPrivate: false))
    let supervisor = rig.supervisor()
    #expect(await supervisor.reRegisterNow().state == .blockedPublicRepo)

    rig.github.repo = .success(RepoInfo(isPrivate: true))
    rig.clock.advance(300)
    _ = await supervisor.tick() // nor once the repository is private again
    #expect(rig.registrar.configureCalls == 0)
    #expect(rig.github.tokenCalls == 0)
}

@Test func reRegisterNowIsRefusedWhileAJobRuns() async {
    let rig = Rig()
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: true))
    rig.log.snapshot = LogSnapshot(currentJob: "build")
    let supervisor = rig.supervisor()

    #expect(await supervisor.reRegisterNow().state == .busy(job: "build"))
    #expect(rig.service.calls.isEmpty)
    #expect(rig.registrar.configureCalls == 0)
}

@Test func reRegisterNowReRegistersAnIdleRunner() async {
    let rig = Rig()
    rig.registrar.configured = true
    rig.registrar.agentID = 9 // the runner GitHub lists is the one this folder registered
    let snapshot = await rig.supervisor().reRegisterNow()
    #expect(rig.registrar.configureCalls == 1)
    #expect(snapshot.state == .connecting)
}

// MARK: - Failures in the safety and repair paths are not swallowed (fix round 1)

@Test func aFailedReloadAfterRemovingSessionCreateStaysOwed() async {
    let rig = Rig()
    rig.service.sessionCreatePresent = true
    rig.service.loadError = ServiceError.launchctl("Bootstrap failed: 5: Input/output error")
    let supervisor = rig.supervisor()

    _ = await supervisor.tick()
    #expect(rig.service.calls == ["unload", "load"])
    #expect(rig.service.current == .notLoaded)

    rig.service.loadError = nil
    rig.clock.advance(1)
    _ = await supervisor.tick()
    #expect(rig.service.calls == ["unload", "load", "load"])
    #expect(rig.service.current == ServiceStatus(loaded: true, pid: 100))

    rig.clock.advance(1)
    _ = await supervisor.tick()
    #expect(rig.service.calls == ["unload", "load", "load"]) // repaired; nothing more is owed
}

@Test func aFailedStopOfAPublicRepositorysRunnerIsRetriedEveryTick() async {
    let rig = Rig()
    rig.github.repo = .success(RepoInfo(isPrivate: false))
    rig.service.uninstallError = ServiceError.launchctl("Operation not permitted")
    let supervisor = rig.supervisor()

    let first = await supervisor.tick()
    #expect(rig.service.calls == ["uninstall"])
    #expect(first.events == [.repositoryBecamePublic])
    // Still running, so the menu must not claim it was stopped for safety.
    guard case .needsAttention(let reason) = first.state else {
        Issue.record("expected needsAttention, got \(first.state)")
        return
    }
    #expect(reason.contains("public"))

    rig.clock.advance(1)
    _ = await supervisor.tick()
    #expect(rig.service.calls == ["uninstall", "uninstall"])

    rig.service.uninstallError = nil
    rig.clock.advance(1)
    #expect(await supervisor.tick().state == .blockedPublicRepo)
    #expect(rig.service.current == .notLoaded)

    rig.clock.advance(1)
    _ = await supervisor.tick()
    #expect(rig.service.calls == ["uninstall", "uninstall", "uninstall"]) // stopped; no more attempts
}

// MARK: - Needs attention clears itself (fix round 1)

@Test func needsAttentionClearsWhenGitHubListsTheRunnerAgain() async {
    let rig = Rig()
    rig.github.runnerResult = .success(nil)
    rig.github.tokenResult = .failure(.unauthorized)
    let supervisor = rig.supervisor()
    var snapshot = await supervisor.tick()
    for delay in [60.0, 300] {
        rig.clock.advance(delay)
        snapshot = await supervisor.tick()
    }
    #expect(snapshot.state == .needsAttention(GitHubError.unauthorized.explanation))

    // Someone re-registered the runner by hand.
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    rig.clock.advance(60)
    #expect(await supervisor.tick().state == .online)
    #expect(rig.github.tokenCalls == 3)
}

// MARK: - The last of Start and Stop wins (fix round 2)

@Test func aStopAfterAQueuedStartWins() async throws {
    let rig = Rig()
    rig.github.runnerResult = .success(nil)
    let supervisor = rig.supervisor()
    let starting = Box<Task<Void, any Error>>()
    rig.registrar.duringConfigure = {
        starting.value = Task { try await supervisor.start() }
        await until { await supervisor.queuedOperationCount == 1 } // Start waits for this tick
        try? await supervisor.stop()
    }

    _ = await supervisor.tick()
    rig.registrar.duringConfigure = nil
    try await starting.value?.value
    #expect(rig.service.current == .notLoaded)
    #expect(!rig.service.calls.contains("install"))
    #expect(!rig.service.calls.contains("load"))
    #expect(await supervisor.tick(forceRemote: true).state == .stopped)
}

@Test func aStartAfterAStopWins() async throws {
    let rig = Rig()
    rig.github.runnerResult = .success(nil)
    let supervisor = rig.supervisor()
    let starting = Box<Task<Void, any Error>>()
    rig.registrar.duringConfigure = { [github = rig.github] in
        try? await supervisor.stop()
        starting.value = Task { try await supervisor.start() }
        await until { await supervisor.queuedOperationCount == 1 }
        github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    }

    _ = await supervisor.tick()
    rig.registrar.duringConfigure = nil
    try await starting.value?.value
    #expect(rig.service.current == ServiceStatus(loaded: true, pid: 100))
    #expect(Array(rig.service.calls.suffix(2)) == ["install", "load"])
    #expect(await supervisor.tick().state == .online)
}

// MARK: - A stopped runner stays stopped across a login (final review C1)

@Test func aPausedRunnerStaysStoppedAcrossALogin() async throws {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await supervisor.tick()
    try await supervisor.stop()
    #expect(!rig.service.installed) // no plist left for launchd to load

    rig.service.simulateLogin()
    #expect(rig.service.current == .notLoaded)
    rig.clock.advance(60)
    #expect(await supervisor.tick().state == .stopped)

    try await supervisor.start() // Resume writes the plist again before loading it
    #expect(rig.service.installed)
    #expect(rig.service.current == ServiceStatus(loaded: true, pid: 100))
}

@Test func aPublicRepositorysRunnerStaysStoppedAcrossALogin() async {
    let rig = Rig()
    rig.github.repo = .success(RepoInfo(isPrivate: false))
    let supervisor = rig.supervisor()
    #expect(await supervisor.tick().state == .blockedPublicRepo)
    #expect(!rig.service.installed)

    rig.service.simulateLogin()
    #expect(rig.service.current == .notLoaded)
}

/// A plist left on disk while the agent is not loaded would start the runner at the next login.
@Test func aPublicRepositorysLeftoverPlistIsDeleted() async {
    let rig = Rig()
    rig.github.repo = .success(RepoInfo(isPrivate: false))
    rig.service.current = .notLoaded
    #expect(await rig.supervisor().tick().state == .blockedPublicRepo)
    #expect(rig.service.calls == ["uninstall"])
    #expect(!rig.service.installed)
}

/// Helmr starts with the runner paused, but launchd loaded it at login from an old plist.
@Test func aPausedRunnerThatCameBackIsStoppedAgain() async {
    let rig = Rig()
    let supervisor = rig.supervisor(userStopped: true)
    #expect(await supervisor.tick().state == .stopped)
    #expect(rig.service.calls == ["uninstall"])
    #expect(rig.service.current == .notLoaded)
    #expect(!rig.service.installed)

    rig.clock.advance(60)
    _ = await supervisor.tick()
    #expect(rig.service.calls == ["uninstall"]) // already stopped: nothing more to do
}

@Test func aFailedStopIsRetriedOnTheNextTick() async throws {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await supervisor.tick()
    rig.service.uninstallError = ServiceError.launchctl("Operation not permitted")
    await #expect(throws: ServiceError.self) { try await supervisor.stop() }

    rig.clock.advance(1)
    let failed = await supervisor.tick()
    #expect(rig.service.calls == ["uninstall", "uninstall"])
    // Still running, so the panel must not claim it is paused.
    guard case .needsAttention(let reason) = failed.state else {
        Issue.record("expected needsAttention, got \(failed.state)")
        return
    }
    #expect(reason.contains("paused"))

    rig.service.uninstallError = nil
    rig.clock.advance(1)
    #expect(await supervisor.tick().state == .stopped)
    #expect(rig.service.current == .notLoaded)
    #expect(!rig.service.installed)
}

/// Stop lands while Start's load is under way, and the second removal fails: a later tick
/// finishes it, so the runner does not keep running or keep a plist.
@Test func aFailedRemovalAfterAStopDuringLoadIsRetried() async throws {
    let rig = Rig()
    let supervisor = rig.supervisor(userStopped: true)
    rig.service.current = .notLoaded
    rig.service.installed = false
    rig.service.duringLoad = { [service = rig.service] in
        try? await supervisor.stop()
        service.uninstallError = ServiceError.launchctl("Operation not permitted")
    }
    await #expect(throws: ServiceError.self) { try await supervisor.start() }
    rig.service.duringLoad = nil
    #expect(rig.service.current.loaded) // the load went through after Stop's removal
    #expect(rig.service.calls == ["install", "load", "uninstall", "uninstall"])

    rig.service.uninstallError = nil
    rig.clock.advance(1)
    #expect(await supervisor.tick().state == .stopped)
    #expect(rig.service.current == .notLoaded)
    #expect(!rig.service.installed)
}

// MARK: - A dead runner is not reported healthy (final review I3)

/// GitHub still says online for a while after the process died; the process is the truth.
@Test func aRunnerWhoseProcessExitedIsNotReportedOnline() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    #expect(await supervisor.tick().state == .online)

    rig.service.current = ServiceStatus(loaded: true, pid: nil, lastExitCode: 1)
    rig.clock.advance(5)
    #expect(await supervisor.tick(forceRemote: true).state == .offline) // GitHub's answer is still "online"
}

/// The listener logs the deleted registration and exits while GitHub's last answer was "online".
@Test func aStaleOnlineAnswerDoesNotHideALostRegistration() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await supervisor.tick()

    rig.service.current = ServiceStatus(loaded: true, pid: nil, lastExitCode: 1)
    rig.log.snapshot = LogSnapshot(registrationDeleted: true)
    rig.clock.advance(5)
    #expect(await supervisor.tick().state == .registrationLost)
    #expect(rig.registrar.configureCalls == 0) // the log line alone does not repair

    rig.github.runnerResult = .success(nil)
    rig.clock.advance(5)
    _ = await supervisor.tick() // well inside five minutes, GitHub is asked and the repair starts
    #expect(rig.github.runnerCalls == 2)
    #expect(rig.registrar.configureCalls == 1)
}

// MARK: - Re-register Now touches only Helmr's own runner (Task 2)

@Test func reRegisterNowReplacesHelmrsOwnRunnerOnGitHub() async {
    let rig = Rig()
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false))
    rig.registrar.configured = true
    rig.registrar.agentID = 9
    let snapshot = await rig.supervisor().reRegisterNow()
    #expect(rig.github.deleted == [9]) // so config.sh, without --replace, can take the name
    #expect(rig.registrar.clearCalls == 1)
    #expect(rig.registrar.configureCalls == 1)
    #expect(rig.service.calls == ["unload", "install", "load"])
    #expect(snapshot.state == .connecting)
    #expect(snapshot.events.contains { if case .reRegistered = $0 { true } else { false } })
}

@Test func reRegisterNowLeavesAnotherRunnerWithTheNameAlone() async {
    let message = "Another runner named Mac-widget is registered on GitHub. Remove it in the repository's runner settings, or give this runner another name."
    for localID in [5, nil] as [Int?] { // another id, or no registration in the folder
        let rig = Rig()
        rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false))
        rig.registrar.configured = localID != nil
        rig.registrar.agentID = localID
        let snapshot = await rig.supervisor().reRegisterNow()
        #expect(rig.github.deleted.isEmpty)
        #expect(rig.service.calls.isEmpty) // nothing unloaded
        #expect(rig.registrar.clearCalls == 0)
        #expect(rig.registrar.configureCalls == 0)
        #expect(rig.github.tokenCalls == 0)
        #expect(rig.registrar.configured == (localID != nil))
        #expect(snapshot.state == .needsAttention(message))
        #expect(snapshot.attention == .repairFailed)
    }
}

@Test func aPauseWhileGitHubDeletesStopsTheReRegistration() async {
    let rig = Rig()
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false))
    rig.registrar.configured = true
    rig.registrar.agentID = 9
    let supervisor = rig.supervisor()
    rig.github.duringDelete = { try? await supervisor.stop() }
    _ = await supervisor.reRegisterNow()
    #expect(rig.github.deleted == [9])
    #expect(rig.registrar.clearCalls == 0)
    #expect(rig.registrar.configureCalls == 0)
    #expect(rig.service.calls == ["uninstall"]) // only the pause's own; nothing is loaded
    #expect(rig.service.current == .notLoaded)
}

// MARK: - Remove (Task 3)

@Test func removeLeavesAnotherRunnerWithTheNameAlone() async throws {
    for localID in [5, nil] as [Int?] { // another id, or no registration in the folder
        let rig = Rig()
        rig.registrar.configured = localID != nil
        rig.registrar.agentID = localID
        #expect(try await rig.supervisor().remove(deleteFolder: false) == .otherRunnerKept)
        #expect(rig.github.deleted.isEmpty)
        #expect(rig.service.calls == ["uninstall"])
        #expect(rig.registrar.clearCalls == 1) // this Mac's side is still removed
    }
}

@Test func removeDeletesHelmrsOwnRunnerOnGitHub() async throws {
    let rig = Rig()
    rig.registrar.configured = true
    rig.registrar.agentID = 9
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false))
    #expect(try await rig.supervisor().remove(deleteFolder: false) == .deregistered)
    #expect(rig.github.deleted == [9])
    #expect(rig.registrar.clearCalls == 1)
}

@Test func aFailedRemoveLeavesTheRunnerPaused() async throws {
    let rig = Rig()
    rig.registrar.configured = true
    rig.registrar.agentID = 9
    let supervisor = rig.supervisor()
    #expect(await supervisor.tick().state == .online)

    rig.service.uninstallError = ServiceError.launchctl("Operation not permitted")
    await #expect(throws: ServiceError.self) { try await supervisor.remove(deleteFolder: false) }
    #expect(rig.github.deleted.isEmpty)
    #expect(rig.registrar.clearCalls == 0)

    rig.service.uninstallError = nil
    rig.clock.advance(3600)
    let snapshot = await supervisor.tick(forceRemote: true)
    #expect(snapshot.state == .stopped) // paused, not removed: its tick still runs
    #expect(rig.service.current == .notLoaded)
    #expect(!rig.service.calls.contains("load"))
    rig.clock.advance(3600)
    #expect(await supervisor.tick(forceRemote: true).state == .stopped) // it never starts by itself

    #expect(try await supervisor.remove(deleteFolder: false) == .deregistered) // Remove can be pressed again
    #expect(rig.github.deleted == [9])
    #expect(rig.registrar.clearCalls == 1)
}

@Test func aStartQueuedBeforeAFailedRemoveGivesUp() async throws {
    let rig = Rig()
    rig.github.runnerResult = .success(nil)
    let supervisor = rig.supervisor()
    let starting = Box<Task<Void, any Error>>()
    let removal = Box<Task<GitHubRemoval, any Error>>()
    rig.registrar.duringConfigure = { [service = rig.service] in
        starting.value = Task { try await supervisor.start() }
        await until { await supervisor.queuedOperationCount == 1 } // Start waits for this tick
        service.uninstallError = ServiceError.launchctl("Operation not permitted")
        removal.value = Task { try await supervisor.remove(deleteFolder: false) }
        await until { service.calls.contains("uninstall") }
    }

    _ = await supervisor.tick()
    rig.registrar.duringConfigure = nil
    await #expect(throws: ServiceError.self) { try await removal.value?.value }
    try await starting.value?.value
    #expect(!rig.service.calls.contains("install")) // the later Remove wins over the queued Start
    #expect(!rig.service.calls.contains("load"))
    rig.service.uninstallError = nil
    #expect(await supervisor.tick(forceRemote: true).state == .stopped)
}

// MARK: - A removal GitHub knows of but this Mac could not finish (fix round 1)

@Test func aRemovalUnfinishedOnThisMacNeverComesBack() async throws {
    let rig = Rig()
    rig.registrar.configured = true
    rig.registrar.agentID = 9
    rig.registrar.clearError = CocoaError(.fileWriteNoPermission)
    let supervisor = rig.supervisor()
    await #expect(throws: SupervisorError.self) { try await supervisor.remove(deleteFolder: false) }
    #expect(rig.github.deleted == [9]) // GitHub was told
    #expect(rig.registrar.configured) // the registration files are still here

    // GitHub no longer lists the runner. Nothing re-registers or starts it.
    rig.clock.advance(3600)
    #expect(await supervisor.tick(forceRemote: true).state == .stopped)
    _ = await supervisor.reRegisterNow()
    await #expect(throws: SupervisorError.self) { try await supervisor.start() } // Resume does nothing
    #expect(rig.registrar.configureCalls == 0)
    #expect(rig.github.tokenCalls == 0)
    #expect(rig.service.calls == ["uninstall"])

    rig.registrar.clearError = nil
    #expect(try await supervisor.remove(deleteFolder: false) == .deregistered) // Remove again finishes
    #expect(!rig.registrar.configured)
    #expect(rig.registrar.clearCalls == 2)
}
