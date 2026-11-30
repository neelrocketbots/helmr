import Foundation
import Testing
@testable import HelmrCore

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
    #expect(GitHubError.unauthorized.explanation.contains("token"))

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
    #expect(try await rig.supervisor().remove(deleteFolder: false) == true)
    #expect(rig.github.deleted == [9])
    #expect(rig.service.calls == ["uninstall"])
    #expect(rig.registrar.clearCalls == 1)

    let offline = Rig()
    offline.github.runnerResult = .failure(.transport("offline"))
    #expect(try await offline.supervisor().remove(deleteFolder: false) == false)
    #expect(offline.registrar.clearCalls == 1) // local removal still happens
}
