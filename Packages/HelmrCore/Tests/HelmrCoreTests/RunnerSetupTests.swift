import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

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
        github.runnerResult = .success(nil) // GitHub lists no runner with this name yet
        registersAs(online: true)
    }

    /// What GitHub lists once config.sh has registered the runner.
    func registersAs(online: Bool) {
        registrar.afterConfigure = { [github] in
            github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: online, busy: false))
        }
    }

    /// Nothing was installed, registered or changed.
    func expectUntouched() {
        #expect(steps.all == [.checking])
        #expect(installer.installed.isEmpty)
        #expect(github.tokenCalls == 0)
        #expect(registrar.configureCalls == 0)
        #expect(registrar.clearCalls == 0)
        #expect(service.calls.isEmpty)
        #expect(github.deleted.isEmpty)
    }

    /// The runner setup made is gone again: no agent, no plist, no registration anywhere.
    func expectFullyUndone() {
        #expect(service.current == .notLoaded)
        #expect(!service.installed)
        #expect(github.deleted == [9])
        #expect(!registrar.configured)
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

@Test func aFolderThatAlreadyHoldsARegistrationIsRefused() async {
    let rig = SetupRig()
    rig.registrar.configured = true
    let folder = HelmrPaths(home: URL(fileURLWithPath: "/h")).runnerRoot(rig.config).path
    await #expect(throws: RunnerSetup.Failure.folderInUse(folder)) { try await rig.run() }
    rig.expectUntouched()
    #expect(rig.registrar.configured) // the registration that was there is left alone
}

/// `acme-foo/bar` and `acme/foo-bar` share the folder `~/.helmr/acme-foo-bar`.
@Test func twoRepositoriesSharingAFolderAreCaught() async throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-setup-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    let paths = HelmrPaths(home: home)
    let first = RunnerConfig(owner: "acme-foo", repo: "bar", runnerName: "Mac-bar", labels: [])
    let second = RunnerConfig(owner: "acme", repo: "foo-bar", runnerName: "Mac-foo-bar", labels: [])
    try FileManager.default.createDirectory(at: paths.runnerRoot(first), withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: paths.runnerRoot(first).appendingPathComponent(".runner"))

    let rig = SetupRig()
    let setup = RunnerSetup(paths: paths, github: rig.github, installer: rig.installer,
                            registrar: Registrar(paths: paths, commands: FakeCommands()), service: rig.service,
                            pause: { _ in })
    await #expect(throws: RunnerSetup.Failure.folderInUse(paths.runnerRoot(second).path)) {
        try await setup.run(second) { _ in }
    }
    #expect(rig.installer.installed.isEmpty)
    #expect(FileManager.default.fileExists(atPath: paths.runnerRoot(first).appendingPathComponent(".runner").path))
}

@Test func anExistingLaunchAgentIsNeverTakenOver() async {
    let installed = SetupRig()
    installed.service.installed = true // its plist is on disk
    await #expect(throws: RunnerSetup.Failure.launchAgentExists(installed.config.serviceLabel)) {
        try await installed.run()
    }
    installed.expectUntouched()
    #expect(installed.service.installed)

    let loaded = SetupRig()
    loaded.service.current = ServiceStatus(loaded: true, pid: 77) // loaded from somewhere else
    await #expect(throws: RunnerSetup.Failure.launchAgentExists(loaded.config.serviceLabel)) {
        try await loaded.run()
    }
    loaded.expectUntouched()
    #expect(loaded.service.current == ServiceStatus(loaded: true, pid: 77))
}

@Test func aRunnerNameGitHubAlreadyListsIsRefused() async {
    let rig = SetupRig()
    rig.github.runnerResult = .success(RemoteRunner(id: 4, name: "Mac-widget", isOnline: true, busy: false))
    await #expect(throws: RunnerSetup.Failure.runnerNameTaken("Mac-widget")) { try await rig.run() }
    rig.expectUntouched() // no config.sh --replace takes the name over

    let offline = SetupRig()
    offline.github.runnerResult = .failure(.transport("offline"))
    await #expect(throws: RunnerSetup.Failure.github(.transport("offline"))) { try await offline.run() }
    offline.expectUntouched()
}

@Test func aRetryAfterAFailedSetupIsNotBlockedByItsOwnLeftovers() async throws {
    let rig = SetupRig()
    rig.registersAs(online: false)
    await #expect(throws: RunnerSetup.Failure.notSeenByGitHub(nil)) { try await rig.run() }

    rig.registersAs(online: true)
    try await rig.run()
    #expect(rig.registrar.configureCalls == 2)
    #expect(rig.service.current == ServiceStatus(loaded: true, pid: 100))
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
    rig.registersAs(online: false)
    await #expect(throws: RunnerSetup.Failure.notSeenByGitHub(nil)) { try await rig.run() }
    #expect(rig.github.runnerCalls == 14) // the name check, 12 confirmations, the cleanup's lookup
    #expect(rig.service.calls == ["install", "load", "uninstall"])
    #expect(rig.service.current == .notLoaded)
    #expect(!rig.service.installed) // no plist for launchd to load at the next login
    rig.expectFullyUndone()
}

@Test func aServiceThatDoesNotStartLeavesNoPlist() async {
    let rig = SetupRig()
    rig.service.loadError = ServiceError.launchctl("Bootstrap failed: 5: Input/output error")
    await #expect(throws: RunnerSetup.Failure.start("Bootstrap failed: 5: Input/output error")) { try await rig.run() }
    #expect(rig.service.calls == ["install", "load", "uninstall"])
    #expect(!rig.service.installed)
    rig.expectFullyUndone()
}

/// The user cancels while setup waits for GitHub. Cleaning up must still work in a cancelled task.
@Test func aCancelledSetupLeavesNoPlist() async {
    let rig = SetupRig()
    rig.registersAs(online: false)
    let setup = RunnerSetup(paths: HelmrPaths(home: URL(fileURLWithPath: "/h")), github: rig.github,
                            installer: rig.installer, registrar: rig.registrar, service: rig.service,
                            pause: { _ in withUnsafeCurrentTask { $0?.cancel() } })
    await #expect(throws: CancellationError.self) { try await setup.run(rig.config) { _ in } }
    #expect(rig.github.runnerCalls < RunnerSetup.confirmTries) // it stops asking at once
    #expect(rig.service.calls == ["install", "load", "uninstall"])
    #expect(rig.service.current == .notLoaded)
    #expect(!rig.service.installed)
    rig.expectFullyUndone()
}

@Test func everyFailureExplainsItself() {
    let failures: [RunnerSetup.Failure] = [
        .invalidRunnerName, .publicRepository, .github(.unauthorized), .install("x"),
        .register("x"), .start("x"), .notSeenByGitHub(nil), .notSeenByGitHub(.transport("offline")),
        .incompleteCleanup(original: "x", leftover: "y"),
        .launchAgentExists("actions.runner.acme-widget.Mac-widget"), .folderInUse("/h/.helmr/acme-widget"),
        .runnerNameTaken("Mac-widget"), .nameNowListed(original: "x", runnerName: "Mac-widget"),
    ]
    for failure in failures { #expect(failure.explanation.count > 20, "\(failure)") }
    #expect(RunnerSetup.Failure.publicRepository.explanation.contains("public"))
}

@Test func anIncompleteCleanupStatesTheReasonThenTheLeftover() {
    let failure = RunnerSetup.Failure.incompleteCleanup(original: "macOS did not start the runner service: x",
                                                        leftover: "the launch agent y could not be removed (z)")
    #expect(failure.explanation
        == "macOS did not start the runner service: x. Helmr could not undo everything: the launch agent y could not be removed (z).")
    // A reason that already ends a sentence keeps its own mark.
    #expect(RunnerSetup.Failure.incompleteCleanup(original: "Setup was cancelled.", leftover: "b").explanation
        == "Setup was cancelled. Helmr could not undo everything: b.")
    #expect(RunnerSetup.Failure.incompleteCleanup(original: "Is it? ", leftover: "b").explanation
        == "Is it? Helmr could not undo everything: b.")
}

@Test func anUndoThatFailsSaysWhatItLeft() async {
    let rig = SetupRig()
    rig.service.loadError = ServiceError.launchctl("Bootstrap failed: 5: Input/output error")
    rig.service.uninstallError = ServiceError.launchctl("Boot-out failed: 3: No such process")
    let original = RunnerSetup.Failure.start("Bootstrap failed: 5: Input/output error").explanation
    await #expect(throws: RunnerSetup.Failure.incompleteCleanup(
        original: original,
        leftover: "the launch agent \(rig.config.serviceLabel) could not be removed (Boot-out failed: 3: No such process)")) {
        try await rig.run()
    }
    // The rest of the undo still ran.
    #expect(rig.github.deleted == [9])
    #expect(!rig.registrar.configured)
}

@Test func aRegistrationGitHubKeepsIsReported() async {
    let rig = SetupRig()
    rig.registersAs(online: false)
    rig.github.deleteError = .transport("offline")
    await #expect(throws: RunnerSetup.Failure.incompleteCleanup(
        original: RunnerSetup.Failure.notSeenByGitHub(nil).explanation,
        leftover: "GitHub still lists the runner Mac-widget (GitHub cannot be reached: offline)")) {
        try await rig.run()
    }
    #expect(!rig.service.installed)
    #expect(!rig.registrar.configured)
}

/// A cancel whose undo fails is not passed off as a clean cancel.
@Test func aCancelledSetupThatLeftSomethingSaysSo() async {
    let rig = SetupRig()
    rig.registersAs(online: false)
    rig.service.uninstallError = ServiceError.launchctl("Boot-out failed: 3: No such process")
    let setup = RunnerSetup(paths: HelmrPaths(home: URL(fileURLWithPath: "/h")), github: rig.github,
                            installer: rig.installer, registrar: rig.registrar, service: rig.service,
                            pause: { _ in withUnsafeCurrentTask { $0?.cancel() } })
    await #expect(throws: RunnerSetup.Failure.incompleteCleanup(
        original: RunnerSetup.cancelledExplanation,
        leftover: "the launch agent \(rig.config.serviceLabel) could not be removed (Boot-out failed: 3: No such process)")) {
        try await setup.run(rig.config) { _ in }
    }
}

@Test func aConfigThatRegisteredThenFailedIsUndone() async {
    let rig = SetupRig()
    // config.sh registers the runner on GitHub and in the folder, then fails.
    rig.registrar.duringConfigure = { [github = rig.github, registrar = rig.registrar] in
        github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false))
        registrar.configured = true
        registrar.agentID = 9
    }
    rig.registrar.configureError = RegistrarError.configFailed("Failed to write the .credentials file")
    await #expect(throws: RunnerSetup.Failure.register("Failed to write the .credentials file")) { try await rig.run() }
    #expect(rig.github.deleted == [9])
    #expect(rig.registrar.clearCalls == 1)
    #expect(!rig.registrar.configured)
    #expect(rig.service.calls.isEmpty) // no agent was installed, so none is removed
}

@Test func aRunnerGitHubNeverSeesNamesTheLastError() async {
    let rig = SetupRig()
    rig.registrar.afterConfigure = { [github = rig.github] in
        // Two failed answers, then GitHub lists the runner offline for the rest of the wait.
        github.runnerAnswers = [.failure(.http(502)), .failure(.transport("The network connection was lost."))]
        github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false))
    }
    let expected = RunnerSetup.Failure.notSeenByGitHub(.transport("The network connection was lost."))
    await #expect(throws: expected) { try await rig.run() }
    #expect(expected.explanation.contains("GitHub cannot be reached: The network connection was lost."))
    #expect(!RunnerSetup.Failure.notSeenByGitHub(nil).explanation.contains("cannot be reached"))
    rig.expectFullyUndone()
}

/// Another Mac registered the name while this config.sh ran, and this one failed first.
@Test func aConfigThatFailedBeforeRegisteringDeletesNothingOnGitHub() async {
    let rig = SetupRig()
    rig.registrar.duringConfigure = { [github = rig.github] in
        github.runnerResult = .success(RemoteRunner(id: 31, name: "Mac-widget", isOnline: true, busy: false))
    }
    rig.registrar.configureError = RegistrarError.configFailed("Http response code: NotFound")
    // GitHub lists the name now, so the failure says so, without deleting it.
    await #expect(throws: RunnerSetup.Failure.nameNowListed(
        original: RunnerSetup.Failure.register("Http response code: NotFound").explanation,
        runnerName: "Mac-widget")) { try await rig.run() }
    #expect(rig.github.deleted.isEmpty)
    #expect(rig.github.runnerResult == .success(RemoteRunner(id: 31, name: "Mac-widget", isOnline: true, busy: false)))
}

/// config.sh registered on GitHub, then failed before it wrote `.runner`. Helmr cannot prove the
/// runner is its own, so it leaves it, but it does not claim that nothing was left.
@Test func aNameGitHubNowListsWithoutAnAgentIDIsReportedNotDeleted() async {
    let rig = SetupRig()
    rig.registrar.duringConfigure = { [github = rig.github] in
        github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false))
    }
    rig.registrar.configureError = RegistrarError.configFailed("Failed to test the connection")
    await #expect(throws: RunnerSetup.Failure.nameNowListed(
        original: RunnerSetup.Failure.register("Failed to test the connection").explanation,
        runnerName: "Mac-widget")) { try await rig.run() }
    #expect(rig.github.deleted.isEmpty)
    #expect(rig.registrar.clearCalls == 1) // the local registration is still cleared
    #expect(rig.service.calls.isEmpty)
}

@Test func aNameGitHubNowListsIsReportedWithWhatElseWasLeft() async {
    let rig = SetupRig()
    rig.registrar.duringConfigure = { [github = rig.github] in
        github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false))
    }
    rig.registrar.configureError = RegistrarError.configFailed("Failed to test the connection")
    rig.registrar.clearError = DiskError()
    let folder = HelmrPaths(home: URL(fileURLWithPath: "/h")).runnerRoot(rig.config).path
    let listed = RunnerSetup.Failure.nameNowListed(
        original: RunnerSetup.Failure.register("Failed to test the connection").explanation, runnerName: "Mac-widget")
    await #expect(throws: RunnerSetup.Failure.incompleteCleanup(
        original: listed.explanation,
        leftover: "the registration in \(folder) could not be deleted (You don’t have permission)")) {
        try await rig.run()
    }
    #expect(rig.github.deleted.isEmpty)
}

@Test func aNameNowListedSaysWhatToDo() {
    let failure = RunnerSetup.Failure.nameNowListed(original: "GitHub did not accept the registration: x",
                                                    runnerName: "Mac-widget")
    #expect(failure.explanation == "GitHub did not accept the registration: x. GitHub now lists a runner named Mac-widget. If it is this Mac’s, remove it in the repository’s runner settings.")
}

/// GitHub lists the name under another runner than the one this folder registered: not Helmr's.
@Test func aSameNamedRunnerWithAnotherIDIsLeftAlone() async {
    let rig = SetupRig()
    rig.registrar.nextAgentID = 5 // this folder registered runner 5; GitHub lists runner 9 under the name
    rig.service.loadError = ServiceError.launchctl("Bootstrap failed: 5: Input/output error")
    await #expect(throws: RunnerSetup.Failure.start("Bootstrap failed: 5: Input/output error")) { try await rig.run() }
    #expect(rig.github.deleted.isEmpty)
    #expect(!rig.registrar.configured) // the local registration is still cleared
    #expect(!rig.service.installed)
}

@Test func aLookupThatFailsDuringTheUndoIsReported() async {
    let rig = SetupRig()
    rig.service.loadError = ServiceError.launchctl("Bootstrap failed: 5: Input/output error")
    rig.registrar.afterConfigure = { [github = rig.github] in
        github.runnerAnswers = [.failure(.transport("offline"))] // the undo's lookup
    }
    await #expect(throws: RunnerSetup.Failure.incompleteCleanup(
        original: RunnerSetup.Failure.start("Bootstrap failed: 5: Input/output error").explanation,
        leftover: "GitHub may still list the runner Mac-widget (GitHub cannot be reached: offline)")) {
        try await rig.run()
    }
    #expect(rig.github.deleted.isEmpty)
    #expect(!rig.registrar.configured)
}

private struct DiskError: LocalizedError {
    var errorDescription: String? { "You don’t have permission." }
}

@Test func aLocalRegistrationThatStaysIsReported() async {
    let rig = SetupRig()
    rig.registersAs(online: false)
    rig.registrar.clearError = DiskError()
    let folder = HelmrPaths(home: URL(fileURLWithPath: "/h")).runnerRoot(rig.config).path
    await #expect(throws: RunnerSetup.Failure.incompleteCleanup(
        original: RunnerSetup.Failure.notSeenByGitHub(nil).explanation,
        leftover: "the registration in \(folder) could not be deleted (You don’t have permission)")) {
        try await rig.run()
    }
    #expect(rig.github.deleted == [9])
    #expect(!rig.service.installed)
}

/// The user cancels while the wait's last lookup is in flight. The transport reports that as a
/// transport error; it is still a cancel, not "GitHub never saw it".
@Test func aCancelDuringTheLastLookupIsACancel() async {
    let rig = SetupRig()
    let offline = RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false)
    rig.registrar.afterConfigure = { [github = rig.github] in
        github.runnerAnswers = Array(repeating: .success(offline), count: RunnerSetup.confirmTries - 1)
            + [.failure(.transport("cancelled"))]
        github.runnerResult = .success(offline)
        github.duringRunnerLookup = { [github] in
            // The name check, then the confirmations: the last one is cancelled.
            if github.runnerCalls == 1 + RunnerSetup.confirmTries { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    await #expect(throws: CancellationError.self) { try await rig.run() }
    rig.expectFullyUndone()
}
