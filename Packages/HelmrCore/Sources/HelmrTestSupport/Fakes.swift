import Foundation
import HelmrCore

/// Records every command instead of running it.
final class FakeCommands: CommandRunning, @unchecked Sendable {
    struct Call: Equatable {
        var executable: String
        var arguments: [String]
        var environment: [String: String]
        var cwd: String?
    }
    /// Calls may arrive from several tasks at once, so the record is guarded.
    private let lock = NSLock()
    private var recorded: [Call] = []
    var calls: [Call] { lock.withLock { recorded } }
    var result = CommandResult(exitCode: 0)
    /// When set, answers each call instead of `result`.
    var respond: ((Call) -> CommandResult)?
    /// When set, each call is recorded and throws this, as a command that timed out or could not start.
    var error: (any Error)?

    func run(_ executable: URL, _ arguments: [String], environment: [String: String],
             cwd: URL?, timeout: TimeInterval) async throws -> CommandResult {
        let call = Call(executable: executable.path, arguments: arguments,
                        environment: environment, cwd: cwd?.path)
        lock.withLock { recorded.append(call) }
        if let error { throw error }
        return respond?(call) ?? result
    }
}

final class FakeGitHub: GitHubAPI, @unchecked Sendable {
    var repo: Result<RepoInfo, GitHubError> = .success(RepoInfo(isPrivate: true))
    var runnerResult: Result<RemoteRunner?, GitHubError> =
        .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    var tokenResult: Result<String, GitHubError> = .success("REG")
    var queued: [[String]] = []
    /// Answered one per lookup, in order, before `runnerResult` is used.
    var runnerAnswers: [Result<RemoteRunner?, GitHubError>] = []
    /// Runs inside each lookup by name, after it is counted, before it answers.
    var duringRunnerLookup: (@Sendable () -> Void)?
    var runnerCalls = 0
    var tokenCalls = 0
    var deleted: [Int] = []
    /// When set, `deleteRunner` throws this and GitHub keeps the runner.
    var deleteError: GitHubError?
    /// Runs inside `deleteRunner` before it answers. Lets a test interleave a call.
    var duringDelete: (@Sendable () async -> Void)?
    var currentJobResult: JobLink?
    var currentJobCalls = 0
    /// Answered one per call, in order; when empty, a fresh runner id from 100 up.
    var jitAnswers: [Result<JITConfig, GitHubError>] = []
    /// Every just-in-time registration asked for: the name and the labels.
    var jitCalls: [(name: String, labels: [String])] = []
    var forkPolicy: Result<ForkApprovalPolicy, GitHubError> = .success(.allExternalContributors)
    var forkPolicyCalls = 0
    var linuxRelease: Result<RunnerRelease, GitHubError> = .success(RunnerRelease(
        version: "2.338.2", assetURL: URL(string: "https://example.test/linux-arm64")!, sha256: "abc123"))
    var linuxReleaseCalls = 0

    func repoInfo() async throws -> RepoInfo { try repo.get() }
    func runner(named name: String) async throws -> RemoteRunner? {
        runnerCalls += 1
        duringRunnerLookup?()
        if !runnerAnswers.isEmpty { return try runnerAnswers.removeFirst().get() }
        return try runnerResult.get()
    }
    func registrationToken() async throws -> String {
        tokenCalls += 1
        return try tokenResult.get()
    }
    /// GitHub forgets a deleted runner, so a later lookup by name finds nothing.
    func deleteRunner(id: Int) async throws {
        await duringDelete?()
        if let deleteError { throw deleteError }
        deleted.append(id)
        if case .success(let runner?) = runnerResult, runner.id == id { runnerResult = .success(nil) }
    }
    func currentJob(runnerName: String) async throws -> JobLink? {
        currentJobCalls += 1
        return currentJobResult
    }
    func queuedJobLabels() async throws -> [[String]] { queued }
    func latestRunnerRelease() async throws -> RunnerRelease {
        RunnerRelease(version: "0", assetURL: URL(string: "https://example.test")!, sha256: "")
    }
    func latestLinuxRunnerRelease() async throws -> RunnerRelease {
        linuxReleaseCalls += 1
        return try linuxRelease.get()
    }
    /// A registration GitHub then lists under the name, offline and idle, as it would.
    func generateJITConfig(name: String, labels: [String]) async throws -> JITConfig {
        jitCalls.append((name, labels))
        let config = jitAnswers.isEmpty
            ? JITConfig(runnerID: 100 + jitCalls.count, encoded: "JIT-\(jitCalls.count)")
            : try jitAnswers.removeFirst().get()
        runnerResult = .success(RemoteRunner(id: config.runnerID, name: name, isOnline: false, busy: false))
        return config
    }
    func forkApprovalPolicy() async throws -> ForkApprovalPolicy {
        forkPolicyCalls += 1
        return try forkPolicy.get()
    }
}

final class FakeService: ServiceControlling, @unchecked Sendable {
    var current = ServiceStatus(loaded: true, pid: 100)
    /// The plist is on disk. A loaded agent was installed first.
    var installed = true
    var sessionCreatePresent = false
    var calls: [String] = []
    /// When set, `load` records the call and throws this, leaving the agent as it was.
    var loadError: (any Error)?
    /// When set, `unload` records the call and throws this, leaving the agent loaded.
    var unloadError: (any Error)?
    /// When set, `uninstall` records the call and throws this, leaving the agent and plist as they were.
    var uninstallError: (any Error)?
    /// Runs inside `load`, while launchctl would be working. Lets a test interleave a call.
    var duringLoad: (@Sendable () async -> Void)?

    func install(_ config: RunnerConfig) throws {
        calls.append("install")
        installed = true
    }
    func isInstalled(_ config: RunnerConfig) -> Bool { installed }
    /// A logout and login: every agent goes away, then launchd loads each plist on disk.
    func simulateLogin() {
        current = installed ? ServiceStatus(loaded: true, pid: 100) : .notLoaded
    }
    func load(_ config: RunnerConfig) async throws {
        calls.append("load")
        await duringLoad?()
        if let loadError { throw loadError }
        current = ServiceStatus(loaded: true, pid: 100)
    }
    func unload(_ config: RunnerConfig) async throws {
        calls.append("unload")
        if let unloadError { throw unloadError }
        current = .notLoaded
    }
    func status(_ config: RunnerConfig) async -> ServiceStatus { current }
    /// The supervisor asks this once per tick that runs, so it counts ticks.
    var repairChecks = 0
    func repairPlist(_ config: RunnerConfig) throws -> PlistRepairs {
        repairChecks += 1
        defer { sessionCreatePresent = false }
        return sessionCreatePresent ? .sessionCreate : []
    }
    /// Throws in a cancelled task, as the real one can while it waits for launchd.
    func uninstall(_ config: RunnerConfig) async throws {
        calls.append("uninstall")
        try Task.checkCancellation()
        if let uninstallError { throw uninstallError }
        current = .notLoaded
        installed = false
    }
}

final class FakeRegistrar: Registering, @unchecked Sendable {
    var configureCalls = 0
    var clearCalls = 0
    var configureError: (any Error)?
    var configureDelay: Duration = .zero
    /// Runs inside `configure`, while config.sh would be working. Lets a test interleave a call.
    var duringConfigure: (@Sendable () async -> Void)?
    /// Runs when `configure` succeeds, as GitHub would then list the runner.
    var afterConfigure: (@Sendable () -> Void)?
    /// The runner folder holds a registration (`.runner`).
    var configured = false
    /// The `agentId` in the folder's `.runner`, while it is configured.
    var agentID: Int?
    /// The id GitHub gives the runner when `configure` succeeds. FakeGitHub lists runner 9.
    var nextAgentID = 9
    /// When set, `clearLocalRegistration` records the call and throws this, keeping the registration.
    var clearError: (any Error)?

    func configure(_ config: RunnerConfig, registrationToken: String) async throws {
        configureCalls += 1
        await duringConfigure?()
        if configureDelay > .zero { try await Task.sleep(for: configureDelay) }
        if let configureError { throw configureError }
        configured = true
        agentID = nextAgentID
        afterConfigure?()
    }
    func clearLocalRegistration(_ config: RunnerConfig) throws {
        clearCalls += 1
        if let clearError { throw clearError }
        configured = false
        agentID = nil
    }
    func isConfigured(_ config: RunnerConfig) -> Bool { configured }
    func registeredAgentID(_ config: RunnerConfig) -> Int? { configured ? agentID : nil }
}

final class FakeInstaller: RunnerInstalling, @unchecked Sendable {
    var installed: [String] = []
    var error: (any Error)?
    func install(_ release: RunnerRelease, into root: URL) async throws {
        if let error { throw error }
        installed.append(root.lastPathComponent)
    }
}

final class TestClock: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(_ seconds: TimeInterval) { date = date.addingTimeInterval(seconds) }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

/// A power assertion that only remembers whether it is held.
final class RecordingAsserter: PowerAsserting {
    var isHeld = false
    var holds = 0
    func hold(reason: String) {
        isHeld = true
        holds += 1
    }
    func release() { isHeld = false }
}

final class FakeAccount: GitHubAccountAPI, @unchecked Sendable {
    var login: Result<String, GitHubError> = .success("acme")
    var repos: Result<[RepoSummary], GitHubError> = .success([])
    /// When set, `currentLogin` waits at it, so a test can start a second call while the first waits.
    var gate: Gate?
    func currentLogin() async throws -> String {
        if let gate { try await gate.pass() }
        return try login.get()
    }
    func adminRepositories() async throws -> [RepoSummary] { try repos.get() }
}
