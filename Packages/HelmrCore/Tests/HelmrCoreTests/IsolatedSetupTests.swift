import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

private final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [IsolatedSetup.Step] = []
    private var states: [RunnerState] = []
    private var removedCount = 0
    private var addedCount = 0
    func add(_ step: IsolatedSetup.Step) { lock.withLock { recorded.append(step) } }
    var all: [IsolatedSetup.Step] { lock.withLock { recorded } }
    /// The states the fleet reports, one per check; the last one repeats.
    func answer(_ list: [RunnerState]) { lock.withLock { states = list } }
    func next() -> RunnerState? { lock.withLock { states.count > 1 ? states.removeFirst() : states.first } }
    private var addedConfigs: [RunnerConfig] = []
    /// What `remove` answers: whether the runner left the fleet and the settings.
    private var removalFinishes = true
    func added(_ config: RunnerConfig? = nil) {
        lock.withLock {
            addedCount += 1
            if let config { addedConfigs.append(config) }
        }
    }
    var additions: Int { lock.withLock { addedCount } }
    var addedRunners: [RunnerConfig] { lock.withLock { addedConfigs } }
    func removed() -> Bool { lock.withLock { removedCount += 1; return removalFinishes } }
    var removals: Int { lock.withLock { removedCount } }
    func removalsFail() { lock.withLock { removalFinishes = false } }
}

private let site = RunnerConfig(owner: "acme", repo: "site", runnerName: "Mac-site", labels: ["site"],
                                kind: .isolated(IsolatedSettings(engine: .colima, cpus: 4, memoryGB: 8)))

private func services(_ github: FakeGitHub, _ engine: FakeContainerEngine, _ steps: Steps) -> IsolatedSetup.Services {
    IsolatedSetup.Services(
        github: github, engine: engine,
        images: ImageBuilds(contextRoot: FileManager.default.temporaryDirectory.appendingPathComponent("helmr-setup-\(UUID().uuidString)")),
        containerfile: "FROM ubuntu:24.04\n",
        add: { config in steps.added(config) }, status: { config in
            steps.next().map { RunnerStatus(config: config, state: $0, checkedAt: Date()) }
        },
        remove: { _ in steps.removed() }, pause: { _ in }, confirmTimeout: 10)
}

@Test func setupStartsTheEngineBuildsTheImageAndWaitsForTheFirstContainer() async throws {
    let github = FakeGitHub(), engine = FakeContainerEngine(kind: .colima), steps = Steps()
    engine.running = false
    steps.answer([.preparing("x"), .connecting, .online])
    let outcome = try await IsolatedSetup.run(site, services: services(github, engine, steps)) { steps.add($0) }
    #expect(outcome.forkPolicy == nil) // private
    #expect(outcome.config == site)
    #expect(steps.all == IsolatedSetup.Step.allCases)
    #expect(engine.calls.first == "start")
    #expect(engine.builds.count == 1)
    #expect(github.jitCalls.isEmpty) // the fleet's supervisor registers the first container, not setup
    #expect(steps.additions == 1)
    #expect(engine.runs.isEmpty) // setup starts no container itself
    #expect(steps.removals == 0)
}

private final class Progress: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [BuildProgress] = []
    func add(_ progress: BuildProgress) { lock.withLock { recorded.append(progress) } }
    var all: [BuildProgress] { lock.withLock { recorded } }
}

@Test func setupPassesTheImageBuildsProgressOn() async throws {
    let github = FakeGitHub(), engine = FakeContainerEngine(kind: .colima), steps = Steps(), progress = Progress()
    engine.buildProgress = [BuildProgress(step: 2, total: 7), BuildProgress(step: 5, total: 7)]
    steps.answer([.online])
    _ = try await IsolatedSetup.run(site, services: services(github, engine, steps), building: progress.add) { _ in }
    #expect(progress.all.map(\.summary) == ["step 2 of 7", "step 5 of 7"])
}

@Test func aPublicRepositoryReturnsItsForkPolicy() async throws {
    let github = FakeGitHub(), engine = FakeContainerEngine(kind: .colima), steps = Steps()
    github.repo = .success(RepoInfo(isPrivate: false))
    github.forkPolicy = .success(.firstTimeContributors)
    steps.answer([.online])
    #expect(try await IsolatedSetup.run(site, services: services(github, engine, steps)) { _ in }.forkPolicy == .firstTimeContributors)
}

@Test func anEngineSmallerThanTheLimitsIsRefusedBeforeAnythingIsBuilt() async {
    let github = FakeGitHub(), engine = FakeContainerEngine(kind: .colima), steps = Steps()
    engine.capacityAnswer = (cpus: 2, memoryGB: 2)
    await #expect(throws: IsolatedSetup.Failure.engineTooSmall(
        "Colima gives containers at most 2 CPUs and 2 GB of memory. Lower the limits in Advanced, or give Colima more in its settings.")) {
        try await IsolatedSetup.run(site, services: services(github, engine, steps)) { _ in }
    }
    #expect(engine.builds.isEmpty)
    #expect(steps.additions == 0)
    #expect(steps.removals == 0)
}

@Test func aFirstContainerThatNeverConnectsTakesTheRunnerOutAgain() async {
    let github = FakeGitHub(), engine = FakeContainerEngine(kind: .colima), steps = Steps()
    steps.answer([.connecting, .needsAttention("Three containers in a row stopped before connecting to GitHub.")])
    await #expect(throws: IsolatedSetup.Failure.notConnected("Three containers in a row stopped before connecting to GitHub.")) {
        try await IsolatedSetup.run(site, services: services(github, engine, steps)) { _ in }
    }
    #expect(steps.removals == 1)

    let slow = Steps()
    slow.answer([.connecting])
    await #expect(throws: IsolatedSetup.Failure.notConnected("The first container did not connect to GitHub within 0 minutes.")) {
        try await IsolatedSetup.run(site, services: services(github, engine, slow)) { _ in }
    }
    #expect(slow.removals == 1)
}

private final class CancelProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var wasCancelled: Bool?
    func record() { lock.withLock { calls += 1; wasCancelled = Task.isCancelled } }
    var removed: Int { lock.withLock { calls } }
    var cancelledInside: Bool? { lock.withLock { wasCancelled } }
}

@Test func aCancelledSetupStillTakesTheRunnerOutInATaskThatIsNotCancelled() async {
    let github = FakeGitHub(), engine = FakeContainerEngine(kind: .colima), steps = Steps()
    steps.answer([.connecting])
    let probe = CancelProbe()
    var base = services(github, engine, steps)
    base.remove = { _ in
        probe.record()
        return true
    }
    // The first pause is setup waiting for the first container: cancel only then, never on a timer.
    let (reached, signal) = AsyncStream<Void>.makeStream()
    base.pause = { _ in
        signal.yield()
        try await Task.sleep(for: .seconds(60))
    }
    let services = base
    let task = Task { try await IsolatedSetup.run(site, services: services) { _ in } }
    for await _ in reached { break }
    task.cancel()
    _ = await task.result
    #expect(probe.removed == 1)
    #expect(probe.cancelledInside == false)
}

@Test func aBuildThatFailsNeverHandsOverOrRemovesTheRunner() async {
    let github = FakeGitHub(), engine = FakeContainerEngine(kind: .colima), steps = Steps()
    engine.buildError = .command("no space left")
    await #expect(throws: IsolatedSetup.Failure.self) {
        try await IsolatedSetup.run(site, services: services(github, engine, steps)) { _ in }
    }
    #expect(steps.additions == 0)
    #expect(steps.removals == 0)
}

// MARK: Limits fitted to the engine

private func limits(_ config: RunnerConfig?) -> [Int]? {
    config?.isolated.map { [$0.cpus, $0.memoryGB] }
}

/// Colima's default profile gives 2 CPUs and 2 GiB: the default limits are lowered to that, and the
/// runner is handed over and returned with them.
@Test func defaultLimitsAreLoweredToWhatTheEngineGives() async throws {
    let github = FakeGitHub(), engine = FakeContainerEngine(kind: .colima), steps = Steps()
    engine.capacityAnswer = (cpus: 2, memoryGB: 2)
    steps.answer([.online])
    let outcome = try await IsolatedSetup.run(site, fitLimits: true, services: services(github, engine, steps)) { _ in }
    #expect(limits(outcome.config) == [2, 2])
    #expect(limits(steps.addedRunners.first) == [2, 2])
    #expect(engine.builds.count == 1)
}

/// Docker Desktop on an 8 GB Mac, or an engine with room to spare: what fits stays.
@Test func defaultLimitsThatFitTheEngineStay() async throws {
    let github = FakeGitHub(), steps = Steps()
    steps.answer([.online])
    let roomy = FakeContainerEngine(kind: .dockerDesktop)
    roomy.capacityAnswer = (cpus: 8, memoryGB: 8)
    #expect(limits(try await IsolatedSetup.run(site, fitLimits: true, services: services(github, roomy, steps)) { _ in }.config) == [4, 8])
    let small = FakeContainerEngine(kind: .dockerDesktop)
    small.capacityAnswer = (cpus: 8, memoryGB: 4)
    #expect(limits(try await IsolatedSetup.run(site, fitLimits: true, services: services(github, small, steps)) { _ in }.config) == [4, 4])
    // Apple container says nothing of its capacity: the limits stay.
    let apple = FakeContainerEngine(kind: .appleContainer)
    #expect(limits(try await IsolatedSetup.run(site, fitLimits: true, services: services(github, apple, steps)) { _ in }.config) == [4, 8])
}

// MARK: Cleanup

@Test func aCleanupThatDoesNotFinishSaysSo() async {
    let github = FakeGitHub(), engine = FakeContainerEngine(kind: .colima), steps = Steps()
    steps.answer([.connecting, .needsAttention("Three containers in a row stopped before connecting to GitHub.")])
    steps.removalsFail()
    await #expect(throws: IsolatedSetup.Failure.cleanupIncomplete(
        original: "Three containers in a row stopped before connecting to GitHub.")) {
        try await IsolatedSetup.run(site, services: services(github, engine, steps)) { _ in }
    }
    #expect(steps.removals == 1)
    #expect(IsolatedSetup.Failure.cleanupIncomplete(original: "It did not connect").explanation
        == "It did not connect. Helmr could not take the runner out again, so a container may still run. It stays in Helmr’s menu, paused: remove it there.")
}

/// The runner was removed from the panel while setup waited for it: setup ends at once, as if
/// cancelled, rather than wait out its time limit.
@Test(.timeLimit(.minutes(1))) func aRunnerRemovedWhileSetupWaitsEndsSetupAsCancelled() async {
    let github = FakeGitHub(), engine = FakeContainerEngine(kind: .colima), steps = Steps()
    steps.answer([]) // the fleet no longer has it
    var base = services(github, engine, steps)
    base.confirmTimeout = 3600
    let services = base
    await #expect(throws: CancellationError.self) {
        try await IsolatedSetup.run(site, services: services) { _ in }
    }
}
