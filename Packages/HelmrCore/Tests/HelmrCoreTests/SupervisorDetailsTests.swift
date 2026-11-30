import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

private struct DetailsRig {
    let github = FakeGitHub()
    let service = FakeService()
    let registrar = FakeRegistrar()
    let clock = TestClock()
    let config = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])

    func supervisor() -> Supervisor {
        Supervisor(config: config, paths: HelmrPaths(home: URL(fileURLWithPath: "/h")),
                   github: github, service: service, registrar: registrar,
                   userStopped: false, watchQueue: false,
                   readLog: { _ in .empty }, now: { [clock] in clock.date })
    }
}

@Test func aHealthySnapshotCarriesProcessAndGitHubDetails() async {
    let rig = DetailsRig()
    rig.service.current = ServiceStatus(loaded: true, pid: 4242, lastExitCode: nil)
    let snapshot = await rig.supervisor().tick()

    #expect(snapshot.state == .online)
    #expect(snapshot.attention == nil)
    #expect(snapshot.details.pid == 4242)
    #expect(snapshot.details.loaded)
    #expect(snapshot.details.remote == .runner(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false)))
    #expect(snapshot.details.remoteCheckedAt == rig.clock.date)
    #expect(snapshot.details.repairAttempts.isEmpty)
}

@Test func anExitedProcessShowsItsExitCode() async {
    let rig = DetailsRig()
    rig.service.current = ServiceStatus(loaded: true, pid: nil, lastExitCode: 1)
    let snapshot = await rig.supervisor().tick()
    #expect(snapshot.details.pid == nil)
    #expect(snapshot.details.lastExitCode == 1)
}

@Test func aRejectedTokenIsACredentialProblemWithEveryAttemptRecorded() async {
    let rig = DetailsRig()
    rig.github.runnerResult = .success(nil)
    rig.github.tokenResult = .failure(.unauthorized)
    let supervisor = rig.supervisor()
    let t0 = rig.clock.date

    var snapshot = await supervisor.tick()
    #expect(snapshot.attention == nil) // still retrying
    #expect(snapshot.details.repairAttempts == [t0])

    rig.clock.advance(60)
    _ = await supervisor.tick()
    rig.clock.advance(300)
    snapshot = await supervisor.tick()

    #expect(snapshot.state == .needsAttention(GitHubError.unauthorized.explanation))
    #expect(snapshot.attention == .credentialRejected)
    #expect(snapshot.details.repairAttempts == [t0, t0.addingTimeInterval(60), t0.addingTimeInterval(360)])

    rig.clock.advance(60)
    #expect(await supervisor.tick().attention == .credentialRejected) // it stays until something changes
}

@Test func aFailingConfigIsARepairFailure() async {
    let rig = DetailsRig()
    rig.github.runnerResult = .success(nil)
    rig.registrar.configureError = RegistrarError.configFailed("Http response code: NotFound")
    let supervisor = rig.supervisor()
    _ = await supervisor.tick()
    rig.clock.advance(60)
    _ = await supervisor.tick()
    rig.clock.advance(300)
    #expect(await supervisor.tick().attention == .repairFailed)
}

@Test func aRunnerThatCannotBeStoppedIsMarkedSo() async {
    let rig = DetailsRig()
    let supervisor = rig.supervisor()
    rig.service.uninstallError = ServiceError.launchctl("Operation not permitted")
    try? await supervisor.stop() // fails, but the user's intent is recorded

    let snapshot = await supervisor.tick()
    guard case .needsAttention = snapshot.state else {
        Issue.record("expected needsAttention, got \(snapshot.state)")
        return
    }
    #expect(snapshot.attention == .cannotStopRunner)

    rig.service.uninstallError = nil
    rig.clock.advance(60)
    let later = await supervisor.tick()
    #expect(later.state == .stopped)
    #expect(later.attention == nil)
    #expect(later.details.loaded == false)
}

@Test func aNewLossStartsAFreshListOfAttempts() async {
    let rig = DetailsRig()
    rig.github.runnerResult = .success(nil)
    let supervisor = rig.supervisor()
    let t0 = rig.clock.date
    #expect(await supervisor.tick().details.repairAttempts == [t0]) // repaired at once

    // GitHub lists it again, then drops it again an hour later.
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    rig.clock.advance(60)
    _ = await supervisor.tick()
    rig.github.runnerResult = .success(nil)
    rig.clock.advance(3600)
    let again = await supervisor.tick(forceRemote: true)
    #expect(again.details.repairAttempts == [t0.addingTimeInterval(3660)])
}

// MARK: - A removed runner needs nothing (fix round 1)

private final class Box<Value>: @unchecked Sendable { var value: Value? }

/// Waits, up to about two seconds, until `condition` holds.
private func until(_ condition: () async -> Bool) async {
    for _ in 0..<2000 {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(1))
    }
}

@Test func aRemovedRunnerNoLongerNeedsAttention() async throws {
    let rig = DetailsRig()
    let supervisor = rig.supervisor()
    rig.service.uninstallError = ServiceError.launchctl("Operation not permitted")
    try? await supervisor.stop()
    #expect(await supervisor.tick().attention == .cannotStopRunner)

    rig.service.uninstallError = nil
    _ = try await supervisor.remove(deleteFolder: false)
    rig.clock.advance(60)
    let snapshot = await supervisor.tick()

    #expect(snapshot.state == .stopped)
    #expect(snapshot.attention == nil)
    #expect(snapshot.details.loaded == false)
    #expect(snapshot.details.pid == nil)
}

@Test func aRemoveDuringATickShowsTheAgentUnloaded() async throws {
    let rig = DetailsRig()
    rig.github.runnerResult = .success(nil)
    let supervisor = rig.supervisor()
    let removal = Box<Task<GitHubRemoval, any Error>>()
    rig.registrar.duringConfigure = { [service = rig.service] in
        removal.value = Task { try await supervisor.remove(deleteFolder: false) }
        await until { service.calls.contains("uninstall") }
    }

    let snapshot = await supervisor.tick()
    _ = try await removal.value?.value

    #expect(snapshot.state == .stopped)
    #expect(snapshot.attention == nil)
    #expect(snapshot.details.loaded == false)
    #expect(snapshot.details.pid == nil)
}
