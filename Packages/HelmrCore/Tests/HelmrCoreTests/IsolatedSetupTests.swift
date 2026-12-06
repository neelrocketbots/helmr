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
    func added() { lock.withLock { addedCount += 1 } }
    var additions: Int { lock.withLock { addedCount } }
    func removed() { lock.withLock { removedCount += 1 } }
    var removals: Int { lock.withLock { removedCount } }
}

private let site = RunnerConfig(owner: "acme", repo: "site", runnerName: "Mac-site", labels: ["site"],
                                kind: .isolated(IsolatedSettings(engine: .colima, cpus: 4, memoryGB: 8)))

private func services(_ github: FakeGitHub, _ engine: FakeContainerEngine, _ steps: Steps) -> IsolatedSetup.Services {
    IsolatedSetup.Services(
        github: github, engine: engine,
        images: ImageBuilds(contextRoot: FileManager.default.temporaryDirectory.appendingPathComponent("helmr-setup-\(UUID().uuidString)")),
        containerfile: "FROM ubuntu:24.04\n",
        add: { _ in steps.added() }, status: { config in
            steps.next().map { RunnerStatus(config: config, state: $0, checkedAt: Date()) }
        },
        remove: { _ in steps.removed() }, pause: { _ in }, confirmTimeout: 10)
}

@Test func setupStartsTheEngineBuildsTheImageAndWaitsForTheFirstContainer() async throws {
    let github = FakeGitHub(), engine = FakeContainerEngine(kind: .colima), steps = Steps()
    engine.running = false
    steps.answer([.preparing("x"), .connecting, .online])
    let policy = try await IsolatedSetup.run(site, services: services(github, engine, steps)) { steps.add($0) }
    #expect(policy == nil) // private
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
    #expect(try await IsolatedSetup.run(site, services: services(github, engine, steps)) { _ in } == .firstTimeContributors)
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
    base.remove = { _ in probe.record() }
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
