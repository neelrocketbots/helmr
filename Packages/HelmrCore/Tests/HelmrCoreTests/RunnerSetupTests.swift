import Foundation
import Testing
@testable import HelmrCore

private struct SetupRig {
    let github = FakeGitHub()
    let installer = FakeInstaller()
    let registrar = FakeRegistrar()
    let service = FakeService()
    let steps = StepLog()
    let config = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])

    final class StepLog: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [RunnerSetup.Step] = []
        func add(_ step: RunnerSetup.Step) { lock.withLock { seen.append(step) } }
        var all: [RunnerSetup.Step] { lock.withLock { seen } }
    }

    init() {
        service.current = .notLoaded
        service.installed = false
    }

    func run(_ config: RunnerConfig? = nil) async throws {
        let setup = RunnerSetup(paths: HelmrPaths(home: URL(fileURLWithPath: "/h")), github: github,
                                installer: installer, registrar: registrar, service: service,
                                pause: { _ in })
        try await setup.run(config ?? self.config) { [steps] in steps.add($0) }
    }
}

@Test func aNormalSetupWalksEveryStep() async throws {
    let rig = SetupRig()
    try await rig.run()
    #expect(rig.steps.all == [.checking, .installing, .registering, .starting, .confirming])
    #expect(rig.installer.installed == ["acme-widget"])
    #expect(rig.registrar.configureCalls == 1)
    #expect(rig.registrar.clearCalls == 0)
    #expect(rig.service.calls == ["install", "load"])
}

@Test func anOldLocalRegistrationIsClearedFirst() async throws {
    let rig = SetupRig()
    rig.registrar.configured = true
    try await rig.run()
    #expect(rig.registrar.clearCalls == 1)
    #expect(rig.registrar.configureCalls == 1)
}

@Test func aPublicRepositoryIsRefusedBeforeAnythingElse() async {
    let rig = SetupRig()
    rig.github.repo = .success(RepoInfo(isPrivate: false))
    await #expect(throws: RunnerSetup.Failure.publicRepository) { try await rig.run() }
    #expect(rig.steps.all == [.checking])
    #expect(rig.installer.installed.isEmpty)
    #expect(rig.github.tokenCalls == 0)
    #expect(rig.service.calls.isEmpty)
}

@Test func aBadRunnerNameIsRefused() async {
    let rig = SetupRig()
    var config = rig.config
    config.runnerName = "has space"
    await #expect(throws: RunnerSetup.Failure.invalidRunnerName) { try await rig.run(config) }
    #expect(rig.steps.all == [.checking])
}

@Test func aMissingPermissionStopsBeforeTheAgentIsLoaded() async {
    let rig = SetupRig()
    rig.github.tokenResult = .failure(.forbidden("Resource not accessible by personal access token"))
    await #expect(throws: RunnerSetup.Failure.github(.forbidden("Resource not accessible by personal access token"))) {
        try await rig.run()
    }
    #expect(rig.service.calls.isEmpty)
}

@Test func aFailedConfigIsReportedAndNothingIsLoaded() async {
    let rig = SetupRig()
    rig.registrar.configureError = RegistrarError.configFailed("Http response code: NotFound")
    await #expect(throws: RunnerSetup.Failure.register("Http response code: NotFound")) { try await rig.run() }
    #expect(rig.service.calls.isEmpty)
}

@Test func aRunnerGitHubNeverSeesIsUnloadedAgain() async {
    let rig = SetupRig()
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false))
    await #expect(throws: RunnerSetup.Failure.notSeenByGitHub) { try await rig.run() }
    #expect(rig.github.runnerCalls == 12)
    #expect(rig.service.calls == ["install", "load", "uninstall"])
    #expect(rig.service.current == .notLoaded)
    #expect(!rig.service.installed) // no plist for launchd to load at the next login
}

@Test func aServiceThatDoesNotStartLeavesNoPlist() async {
    let rig = SetupRig()
    rig.service.loadError = ServiceError.launchctl("Bootstrap failed: 5: Input/output error")
    await #expect(throws: RunnerSetup.Failure.start("Bootstrap failed: 5: Input/output error")) { try await rig.run() }
    #expect(rig.service.calls == ["install", "load", "uninstall"])
    #expect(!rig.service.installed)
}

/// The user cancels while setup waits for GitHub. Cleaning up must still work in a cancelled task.
@Test func aCancelledSetupLeavesNoPlist() async {
    let rig = SetupRig()
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false))
    let setup = RunnerSetup(paths: HelmrPaths(home: URL(fileURLWithPath: "/h")), github: rig.github,
                            installer: rig.installer, registrar: rig.registrar, service: rig.service,
                            pause: { _ in withUnsafeCurrentTask { $0?.cancel() } })
    await #expect(throws: CancellationError.self) { try await setup.run(rig.config) { _ in } }
    #expect(rig.github.runnerCalls < RunnerSetup.confirmTries) // it stops asking at once
    #expect(rig.service.calls == ["install", "load", "uninstall"])
    #expect(rig.service.current == .notLoaded)
    #expect(!rig.service.installed)
}

@Test func everyFailureExplainsItself() {
    let failures: [RunnerSetup.Failure] = [
        .invalidRunnerName, .publicRepository, .github(.unauthorized), .install("x"),
        .register("x"), .start("x"), .notSeenByGitHub,
    ]
    for failure in failures { #expect(failure.explanation.count > 20, "\(failure)") }
    #expect(RunnerSetup.Failure.publicRepository.explanation.contains("public"))
}
