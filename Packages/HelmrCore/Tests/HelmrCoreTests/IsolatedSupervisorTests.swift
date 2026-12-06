import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}

private final class Wakes: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [TimeInterval] = []
    func add(_ delay: TimeInterval) { lock.withLock { recorded.append(delay) } }
    var all: [TimeInterval] { lock.withLock { recorded } }
}

/// Waits, up to about two seconds, until `condition` holds. false if it never did.
private func until(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<2000 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return false
}

private final class Rig: Sendable {
    let config: RunnerConfig
    let github = FakeGitHub()
    let engine: FakeContainerEngine
    /// Each rig's own home, so the ids one test's supervisor issued never reach another's.
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-iso-\(UUID().uuidString)")
    let contextRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("helmr-isolated-\(UUID().uuidString)")
    let images: ImageBuilds
    let feed: ConsoleFeed
    let clock = Clock()
    let wakes = Wakes()
    let containerfile = "FROM ubuntu:24.04\n"

    /// `other`: a runner for another repository on the same engine, with the same image builds.
    /// `feed`: by default in memory only.
    init(repo: String = "Site", sharingEngineWith other: Rig? = nil, feed: ConsoleFeed = ConsoleFeed()) {
        self.feed = feed
        config = RunnerConfig(owner: "acme", repo: repo, runnerName: "Mac-\(repo.lowercased())",
                              labels: [repo.lowercased()],
                              kind: .isolated(IsolatedSettings(engine: .colima, cpus: 2, memoryGB: 4)))
        engine = other?.engine ?? FakeContainerEngine(kind: .colima)
        images = other?.images ?? ImageBuilds(contextRoot: contextRoot)
        github.runnerResult = .success(nil) // nothing registered between jobs
    }

    deinit {
        try? FileManager.default.removeItem(at: home)
        try? FileManager.default.removeItem(at: contextRoot)
    }

    var image: RunnerImage { RunnerImage(runnerVersion: "2.338.2", containerfile: containerfile) }
    var engineKey: String { ImageBuilds.engineKey(config.isolated!) }

    /// `pause` stands for the wait between two looks at an adopted container, `timeout` for the
    /// longest wait for a stopped container's watcher.
    /// `isStored`: whether a runner label belongs to a stored runner. By default every one does.
    func supervisor(paused: Bool = false, containerfile: String?? = nil,
                    pause: @escaping @Sendable (TimeInterval) async -> Void = { _ in await Task.yield() },
                    timeout: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
                    isStored: @escaping @Sendable (String) -> Bool = { _ in true })
        -> IsolatedSupervisor {
        let clock = clock, wakes = wakes
        return IsolatedSupervisor(
            config: config, paths: HelmrPaths(home: home), github: github,
            engine: engine, images: images, containerfile: containerfile ?? self.containerfile, feed: feed,
            userStopped: paused, watchQueue: false, wake: { wakes.add($0) }, pause: pause, timeout: timeout,
            now: { clock.now }, makeSuffix: { "1a2b3c4d" }, isStoredRunner: isStored)
    }

    /// Ticks until a container waits for a job.
    func launched(_ supervisor: IsolatedSupervisor) async -> Snapshot {
        var last = await supervisor.tick()
        let waiting = await until {
            last = await supervisor.tick()
            return last.details.isolated?.containerID != nil || last.state.isAttention
        }
        #expect(waiting)
        return last
    }

    /// The container the runner started last connects, as the runner prints it.
    func connect() async {
        engine.latest?.emit("√ Connected to GitHub")
        engine.latest?.emit("2026-12-05 10:00:00Z: Listening for Jobs")
        #expect(await until { feed.snapshot.sessionCreatedAt != nil })
        if case .success(let listed?) = github.runnerResult {
            github.runnerResult = .success(RemoteRunner(id: listed.id, name: listed.name, isOnline: true, busy: false))
        }
    }

    /// The container the runner started last takes a job.
    func runs(_ job: String) async {
        engine.latest?.emit("2026-12-05 10:01:00Z: Running job: \(job)")
        #expect(await until { feed.snapshot.currentJob == job })
    }
}

private extension RunnerState {
    var isAttention: Bool { if case .needsAttention = self { true } else { false } }
}

@Test(.timeLimit(.minutes(1))) func theFirstContainerStartsAfterTheImageIsBuilt() async {
    let rig = Rig()
    rig.engine.running = false
    let supervisor = rig.supervisor()
    let first = await supervisor.tick()
    #expect(first.state == .preparing("Starting Colima."))
    let snapshot = await rig.launched(supervisor)

    #expect(rig.engine.calls.prefix(2) == ["start", "build \(rig.image.tag)"])
    #expect(rig.engine.builds.first?.arguments["RUNNER_SHA256"] == "abc123")
    #expect(rig.github.jitCalls.count == 1)
    #expect(rig.github.jitCalls.first?.name == "Mac-site")
    #expect(rig.github.jitCalls.first?.labels == ["self-hosted", "Linux", "ARM64", "site"])
    let spec = rig.engine.runs.first
    #expect(spec?.name == "helmr-acme-site-1a2b3c4d")
    #expect(spec?.image == rig.image.tag)
    #expect(spec?.environment == ["HELMR_JITCONFIG": "JIT-1"])
    #expect(spec?.cpus == 2 && spec?.memoryGB == 4)
    #expect(spec?.labels == [ContainerLabels.runner: rig.config.serviceLabel, ContainerLabels.runnerID: "101",
                             ContainerLabels.startedAt: "1800000000", ContainerLabels.image: rig.image.tag])
    #expect(snapshot.state == .connecting)
    #expect(snapshot.details.isolated?.imageTag == rig.image.tag)
    #expect(rig.wakes.all.contains(121)) // checks again once the connect time is up

    await rig.connect()
    #expect(await supervisor.tick(forceRemote: true).state == .online)
}

@Test(.timeLimit(.minutes(1))) func gitHubIsAskedAgainOnceAContainerConnects() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    rig.clock.advance(10)
    let before = rig.github.runnerCalls
    await rig.connect() // GitHub now lists the runner online
    let snapshot = await supervisor.tick()
    #expect(rig.github.runnerCalls == before + 1)
    #expect(snapshot.details.remote == .runner(RemoteRunner(id: 101, name: "Mac-site", isOnline: true, busy: false)))
    #expect(snapshot.details.remoteCheckedAt == rig.clock.now)
    // Once per connection: the next ticks keep to the schedule.
    _ = await supervisor.tick()
    _ = await supervisor.tick()
    #expect(rig.github.runnerCalls == before + 1)

    // The next container connects too: asked once more.
    await rig.runs("build")
    rig.engine.latest?.emit("2026-12-05 10:03:00Z: Job build completed with result: Succeeded")
    #expect(await until { rig.feed.snapshot.currentJob == nil })
    rig.github.runnerResult = .success(nil) // GitHub removes a just-in-time runner after its job
    rig.engine.exit("helmr-acme-site-1a2b3c4d", code: 0)
    #expect(await until {
        _ = await supervisor.tick()
        return rig.github.jitCalls.count == 2 && rig.engine.live.count == 1
    })
    let second = rig.github.runnerCalls
    await rig.connect()
    #expect(await supervisor.tick().details.remote
        == .runner(RemoteRunner(id: 102, name: "Mac-site", isOnline: true, busy: false)))
    #expect(rig.github.runnerCalls == second + 1)
}

@Test(.timeLimit(.minutes(1))) func everyJobGetsAFreshContainerAndOnlyOneWaits() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    await rig.connect()
    await rig.runs("build")
    #expect(await supervisor.tick().state == .busy(job: "build"))
    #expect(rig.engine.live.count == 1) // no second container while the first one works

    rig.engine.latest?.emit("2026-12-05 10:03:00Z: Job build completed with result: Succeeded")
    #expect(await until { rig.feed.snapshot.currentJob == nil })
    rig.github.runnerResult = .success(nil) // GitHub removes a just-in-time runner after its job
    let zeroWakes = rig.wakes.all.filter { $0 == 0 }.count
    rig.engine.exit("helmr-acme-site-1a2b3c4d", code: 0)
    #expect(await until { rig.wakes.all.filter { $0 == 0 }.count > zeroWakes }) // the container's end asks for a check
    let next = await supervisor.tick()
    #expect(rig.engine.calls.contains("delete helmr-acme-site-1a2b3c4d"))
    #expect(next.details.isolated?.containerExitCode == 0)
    #expect(rig.engine.runs.count == 2 && rig.github.jitCalls.count == 2)
    #expect(rig.engine.live.count == 1)
    #expect(rig.engine.builds.count == 1) // the image is reused
}

@Test(.timeLimit(.minutes(1))) func containersThatNeverConnectAreStoppedAndThreeInARowNeedTheUser() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    for round in 1...3 {
        rig.engine.latest?.emit("An error occurred: Not configured. Run config.(sh/cmd) to configure the runner.")
        rig.clock.advance(IsolatedSupervisor.connectTimeout + 1)
        let snapshot = await supervisor.tick()
        #expect(rig.engine.calls.filter { $0.hasPrefix("stop ") }.count == round)
        #expect(rig.github.deleted.contains(100 + round)) // its registration goes too
        if round < 3 {
            #expect(snapshot.state == .connecting) // the next container was started at once
        } else {
            #expect(snapshot.attention == .containerFailing)
            #expect(snapshot.state == .needsAttention(
                "Three containers in a row stopped before connecting to GitHub. Not configured. Run config.(sh/cmd) to configure the runner."))
            #expect(rig.engine.live.isEmpty)
        }
    }
    _ = await supervisor.reRegisterNow() // Try Again
    #expect(rig.engine.live.count == 1)
}

@Test(.timeLimit(.minutes(1))) func afterARelaunchTheBusyContainerIsKeptAndTheRestCleanedUp() async throws {
    let rig = Rig()
    try await rig.engine.buildImage(tag: rig.image.tag, context: URL(fileURLWithPath: "/x"), arguments: [:])
    let label = rig.config.serviceLabel
    rig.engine.adopt(ContainerInfo(id: "busy", labels: [ContainerLabels.runner: label, ContainerLabels.runnerID: "7"],
                                   state: .running))
    rig.engine.adopt(ContainerInfo(id: "idle", labels: [ContainerLabels.runner: label, ContainerLabels.runnerID: "8"],
                                   state: .running))
    rig.engine.adopt(ContainerInfo(id: "done", labels: [ContainerLabels.runner: label, ContainerLabels.runnerID: "6"],
                                   state: .exited(0)))
    rig.github.runnerResult = .success(RemoteRunner(id: 7, name: "Mac-site", isOnline: true, busy: true))
    let supervisor = rig.supervisor()
    let snapshot = await rig.launched(supervisor)

    #expect(snapshot.details.isolated?.containerID == "busy")
    #expect(snapshot.state == .busy(job: nil))
    #expect(rig.engine.calls.contains("follow busy"))
    #expect(rig.engine.calls.contains("delete done"))
    #expect(rig.engine.calls.contains("stop idle") && rig.engine.calls.contains("delete idle"))
    #expect(rig.github.deleted == [8])
    #expect(rig.github.jitCalls.isEmpty) // no second container while the adopted one works

    rig.engine.exit("busy", code: 0)
    rig.github.runnerResult = .success(nil)
    #expect(await until { await supervisor.tick().details.isolated?.containerID == "helmr-acme-site-1a2b3c4d" })
    #expect(rig.engine.calls.contains("delete busy"))
}

@Test(.timeLimit(.minutes(1))) func whenFollowingDoesNotEndAtExitTheEngineIsAsked() async throws {
    let rig = Rig()
    rig.engine.followEndsWhenContainerExits = false
    try await rig.engine.buildImage(tag: rig.image.tag, context: URL(fileURLWithPath: "/x"), arguments: [:])
    rig.engine.adopt(ContainerInfo(id: "busy", labels: [ContainerLabels.runner: rig.config.serviceLabel,
                                                        ContainerLabels.runnerID: "7"], state: .running))
    rig.github.runnerResult = .success(RemoteRunner(id: 7, name: "Mac-site", isOnline: true, busy: true))
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    rig.engine.exit("busy", code: 3)
    rig.github.runnerResult = .success(nil)
    #expect(await until { rig.engine.attachment("busy")?.detached == true })
    #expect(await until { await supervisor.tick().details.isolated?.containerExitCode == 3 })
}

@Test(.timeLimit(.minutes(1))) func anEngineErrorWhileInspectingKeepsTheAdoptedContainer() async throws {
    let rig = Rig()
    rig.engine.followEndsWhenContainerExits = false
    try await rig.engine.buildImage(tag: rig.image.tag, context: URL(fileURLWithPath: "/x"), arguments: [:])
    rig.engine.adopt(ContainerInfo(id: "busy", labels: [ContainerLabels.runner: rig.config.serviceLabel,
                                                        ContainerLabels.runnerID: "7"], state: .running))
    rig.github.runnerResult = .success(RemoteRunner(id: 7, name: "Mac-site", isOnline: true, busy: true))
    let looks = Wakes()
    let engine = rig.engine
    let supervisor = rig.supervisor(pause: { _ in
        looks.add(1)
        // The first look after adoption meets an engine that does not answer; the next ones do.
        if looks.all.count == 1 { engine.running = false }
        if looks.all.count == 2 { engine.running = true }
        await Task.yield()
    })
    _ = await rig.launched(supervisor)
    #expect(await until { looks.all.count >= 4 }) // the watcher looked again after the failure
    let snapshot = await supervisor.tick()
    #expect(snapshot.details.isolated?.containerID == "busy")
    #expect(snapshot.state == .busy(job: nil))
    #expect(rig.engine.attachment("busy")?.detached == false)
    #expect(!rig.engine.calls.contains("delete busy"))
    #expect(rig.engine.runs.isEmpty && rig.github.jitCalls.isEmpty) // no second container

    rig.engine.exit("busy", code: 0)
    rig.github.runnerResult = .success(nil)
    #expect(await until { await supervisor.tick().details.isolated?.containerExitCode == 0 })
    #expect(rig.engine.calls.contains("delete busy"))
}

@Test(.timeLimit(.minutes(1))) func pausingDeletesTheWaitingContainerButLetsAJobFinish() async throws {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    await rig.connect()
    try await supervisor.stop()
    #expect(rig.engine.live.isEmpty)
    #expect(rig.github.deleted == [101])
    #expect(await supervisor.tick().state == .stopped)
    #expect(rig.engine.runs.count == 1) // nothing new while paused

    try await supervisor.start()
    _ = await rig.launched(supervisor)
    await rig.connect()
    await rig.runs("deploy")
    _ = await supervisor.tick()
    try await supervisor.stop()
    #expect(rig.engine.live.count == 1) // the job goes on
    #expect(await supervisor.tick().state == .busy(job: "deploy"))
    rig.engine.exit("helmr-acme-site-1a2b3c4d", code: 0)
    #expect(await until { await supervisor.tick().state == .stopped })
    #expect(rig.engine.runs.count == 2)
}

@Test(.timeLimit(.minutes(1))) func removingStopsEverythingAndDeletesTheUnusedImage() async throws {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    await rig.connect()
    await rig.runs("build")
    let outcome = try await supervisor.remove(deleteFolder: false)
    #expect(outcome == .deregistered)
    #expect(rig.engine.all.isEmpty)
    #expect(rig.github.deleted == [101])
    #expect(rig.engine.images.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: HelmrPaths(home: rig.home).issuedRunnerIDs(rig.config).path))
    #expect(await supervisor.tick().state == .stopped)
    #expect(rig.github.jitCalls.count == 1)
}

@Test(.timeLimit(.minutes(1))) func aNameGitHubStillListsIsFreedOnlyWhenHelmrIssuedIt() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    // The first container never connected; GitHub kept its registration, and the delete failed.
    let deletes = Wakes()
    rig.github.duringDelete = { [github = rig.github] in
        deletes.add(1)
        github.deleteError = deletes.all.count == 1 ? .transport("offline") : nil
    }
    rig.clock.advance(IsolatedSupervisor.connectTimeout + 1)
    rig.github.jitAnswers = [.failure(.http(409)), .success(JITConfig(runnerID: 102, encoded: "JIT-2"))]
    _ = await supervisor.tick()
    #expect(rig.github.deleted == [101]) // a leftover Helmr made: deleted, and asked again
    #expect(rig.engine.live.count == 1)

    let other = Rig()
    other.github.runnerResult = .success(RemoteRunner(id: 55, name: "Mac-site", isOnline: false, busy: false))
    other.github.jitAnswers = [.failure(.http(409))]
    let blocked = await other.launched(other.supervisor())
    #expect(blocked.attention == .repairFailed)
    #expect(other.github.deleted.isEmpty) // never someone else's runner
}

@Test(.timeLimit(.minutes(1))) func aRegistrationLeftWhileHelmrWasClosedIsStillHelmrs() async throws {
    let rig = Rig()
    _ = await rig.launched(rig.supervisor()) // runner 101
    // Helmr closes, and its container is deleted meanwhile. GitHub still lists runner 101, offline.
    for container in rig.engine.all {
        try await rig.engine.stop(container.id)
        try await rig.engine.delete(container.id)
    }
    #expect(rig.engine.all.isEmpty)
    rig.github.runnerResult = .success(RemoteRunner(id: 101, name: "Mac-site", isOnline: false, busy: false))
    rig.github.jitAnswers = [.failure(.http(409)), .success(JITConfig(runnerID: 102, encoded: "JIT-2"))]

    let relaunched = await rig.launched(rig.supervisor()) // the same home: Helmr after a relaunch
    #expect(relaunched.attention == nil)
    #expect(rig.github.deleted == [101])
    #expect(rig.engine.live.count == 1)
    #expect(rig.engine.runs.last?.labels[ContainerLabels.runnerID] == "102")
    #expect(rig.engine.runs.last?.environment == ["HELMR_JITCONFIG": "JIT-2"])
}

@Test(.timeLimit(.minutes(1))) func anEngineThatWillNotStartNeedsTheUserUntilTryAgain() async {
    let rig = Rig()
    rig.engine.running = false
    rig.engine.startError = .notRunning("exit status 1")
    let supervisor = rig.supervisor()
    let failed = await rig.launched(supervisor)
    #expect(failed.attention == .engineNotRunning)
    let starts = rig.engine.calls.filter { $0 == "start" }.count
    _ = await supervisor.tick(forceRemote: true)
    #expect(rig.engine.calls.filter { $0 == "start" }.count == starts) // sticky: no start at every check

    rig.engine.startError = nil
    _ = await supervisor.reRegisterNow()
    #expect(await rig.launched(supervisor).details.isolated?.containerID != nil)

    let missing = Rig()
    missing.engine.installed = false
    #expect(await missing.launched(missing.supervisor()).attention == .engineMissing)
    let unbundled = Rig()
    #expect(await unbundled.launched(unbundled.supervisor(containerfile: .some(nil))).attention == .imageBuildFailed)
}

@Test(.timeLimit(.minutes(1))) func aJobPastGitHubsLimitIsStopped() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    await rig.connect()
    await rig.runs("soak")
    _ = await supervisor.tick()
    rig.clock.advance(IsolatedSupervisor.jobLimit - 1)
    #expect(await supervisor.tick().state == .busy(job: "soak"))
    rig.clock.advance(2)
    let stopped = await supervisor.tick()
    #expect(stopped.events == [.jobStoppedAtTimeLimit])
    #expect(rig.engine.calls.contains("stop helmr-acme-site-1a2b3c4d"))
    #expect(stopped.details.isolated?.containerExitCode == 143)
}

@Test(.timeLimit(.minutes(1))) func aNewRunnerReleaseBuildsANewImageAndDropsTheOld() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    await rig.connect()
    rig.github.linuxRelease = .success(RunnerRelease(version: "2.339.0", assetURL: URL(string: "https://example.test/new")!,
                                                     sha256: "def456"))
    rig.clock.advance(IsolatedSupervisor.releaseCheck)
    _ = await supervisor.tick()
    let oldTag = rig.image.tag
    let newTag = RunnerImage(runnerVersion: "2.339.0", containerfile: rig.containerfile).tag
    #expect(await until { await supervisor.tick().details.isolated?.imageTag == newTag })
    #expect(rig.engine.live.count == 1) // the waiting container stays, with its image
    #expect(rig.engine.images == [oldTag, newTag])

    // Its job ends; the next container starts from the new image, and the old one goes.
    await rig.runs("build")
    rig.github.runnerResult = .success(nil)
    rig.engine.exit("helmr-acme-site-1a2b3c4d", code: 0)
    #expect(await until { await supervisor.tick().details.isolated?.containerExitCode == 0 })
    #expect(rig.engine.runs.count == 2 && rig.engine.runs.last?.image == newTag)
    #expect(rig.engine.images == [newTag])
    let calls = rig.engine.calls
    let containerGone = calls.firstIndex(of: "delete helmr-acme-site-1a2b3c4d")
    let imageGone = calls.firstIndex(of: "deleteImage \(oldTag)")
    #expect(containerGone != nil && imageGone != nil && containerGone! < imageGone!) // only once unused
}

@Test(.timeLimit(.minutes(1))) func anImageAnotherRunnerPreparedSurvivesARemove() async throws {
    let a = Rig()
    let b = Rig(repo: "Other", sharingEngineWith: a)
    let supervisorA = a.supervisor(), supervisorB = b.supervisor()
    _ = await a.launched(supervisorA)
    await a.connect()
    _ = await b.launched(supervisorB)
    await b.connect()
    let oldTag = a.image.tag
    let newTag = RunnerImage(runnerVersion: "2.339.0", containerfile: a.containerfile).tag

    // A new release: both runners prepare it while their waiting containers keep the old image.
    for rig in [a, b] {
        rig.github.linuxRelease = .success(RunnerRelease(version: "2.339.0",
                                                         assetURL: URL(string: "https://example.test/new")!,
                                                         sha256: "def456"))
        rig.clock.advance(IsolatedSupervisor.releaseCheck)
    }
    #expect(await until { await supervisorA.tick().details.isolated?.imageTag == newTag })
    #expect(await until { await supervisorB.tick().details.isolated?.imageTag == newTag })
    #expect(a.engine.images == [oldTag, newTag])

    // A's container ends and the next starts from the new image; then A is removed.
    a.github.runnerResult = .success(nil)
    a.engine.exit("helmr-acme-site-1a2b3c4d", code: 0)
    #expect(await until { await supervisorA.tick().details.isolated?.containerExitCode == 0 })
    #expect(a.engine.runs.last?.image == newTag)
    #expect(try await supervisorA.remove(deleteFolder: false) == .deregistered)
    #expect(a.engine.images.contains(newTag)) // B has prepared it

    // B's container ends; the next starts from the image B prepared, with no build.
    b.github.runnerResult = .success(nil)
    b.engine.exit("helmr-acme-other-1a2b3c4d", code: 0)
    #expect(await until { await supervisorB.tick().details.isolated?.containerExitCode == 0 })
    #expect(b.engine.runs.last?.name == "helmr-acme-other-1a2b3c4d" && b.engine.runs.last?.image == newTag)
    #expect(b.engine.live.count == 1)
    #expect(b.engine.builds.count == 2) // the old image and the new, once each
    #expect(b.engine.images == [newTag]) // the old one goes once no runner holds it
}

@Test(.timeLimit(.minutes(1))) func aFailedRebuildKeepsTheWorkingImage() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    await rig.connect()
    rig.github.linuxRelease = .success(RunnerRelease(version: "2.339.0", assetURL: URL(string: "https://example.test/new")!,
                                                     sha256: "def456"))
    rig.engine.buildError = .command("the runner download failed")
    rig.clock.advance(IsolatedSupervisor.releaseCheck)
    _ = await supervisor.tick()
    #expect(await until { rig.wakes.all.contains(RemoteSchedule.activeInterval) }) // the build ended, failed
    let after = await supervisor.tick()
    #expect(after.attention == nil && after.state == .online)
    #expect(after.details.isolated?.imageTag == rig.image.tag)

    // The next container starts from the image that works.
    await rig.runs("build")
    rig.github.runnerResult = .success(nil)
    rig.engine.exit("helmr-acme-site-1a2b3c4d", code: 0)
    #expect(await until { await supervisor.tick().details.isolated?.containerExitCode == 0 })
    #expect(rig.engine.runs.count == 2 && rig.engine.runs.last?.image == rig.image.tag)
    rig.clock.advance(RemoteSchedule.activeInterval)
    _ = await supervisor.tick()
    #expect(rig.engine.builds.count == 2) // not again before the next release check

    rig.engine.buildError = nil
    rig.clock.advance(IsolatedSupervisor.releaseCheck)
    _ = await supervisor.tick()
    let newTag = RunnerImage(runnerVersion: "2.339.0", containerfile: rig.containerfile).tag
    #expect(await until { await supervisor.tick().details.isolated?.imageTag == newTag })
}

@Test(.timeLimit(.minutes(1))) func aStopTheEngineRefusesIsTriedAgainWithoutHoldingTheRunner() async throws {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor) // and it never connects
    rig.engine.stopError = .command("the engine did not answer")
    rig.clock.advance(IsolatedSupervisor.connectTimeout + 1)
    let refused = await supervisor.tick()
    #expect(refused.details.isolated?.containerID == "helmr-acme-site-1a2b3c4d")
    _ = await supervisor.tick() // the next check tries again
    #expect(rig.engine.calls.filter { $0.hasPrefix("stop ") }.count == 2)
    await #expect(throws: EngineError.command("the engine did not answer")) { try await supervisor.stop() }

    rig.engine.stopError = nil
    let stopped = await supervisor.tick()
    #expect(stopped.state == .stopped)
    #expect(rig.engine.live.isEmpty)
    #expect(rig.github.jitCalls.count == 1)
}

@Test(.timeLimit(.minutes(1))) func beforeTheBuildSaysAStepThePreparingTextSaysItTakesAWhile() async throws {
    let rig = Rig()
    let gate = Gate()
    rig.engine.buildGate = gate
    let supervisor = rig.supervisor()
    _ = await supervisor.tick()
    await gate.reached()
    #expect(await supervisor.tick().state == .preparing("Building the runner image. The first build takes a few minutes."))
    gate.open()
    #expect(await rig.launched(supervisor).state == .connecting)
}

@Test(.timeLimit(.minutes(1))) func theBuildsProgressReachesThePreparingText() async throws {
    let rig = Rig()
    let gate = Gate()
    rig.engine.buildGate = gate
    rig.engine.buildProgress = [BuildProgress(step: 1, total: 5), BuildProgress(step: 3, total: 5)]
    let supervisor = rig.supervisor()
    _ = await supervisor.tick()
    await gate.reached()
    var state = await supervisor.tick().state
    let shown = await until {
        state = await supervisor.tick().state
        return state == .preparing("Building the runner image: step 3 of 5.")
    }
    #expect(shown, "\(state)")
    gate.open()
    let snapshot = await rig.launched(supervisor)
    #expect(snapshot.state == .connecting)
}

/// A build step reaches the panel within a second, not at the next check: each step change asks
/// the fleet to look, at most once a second.
@Test(.timeLimit(.minutes(1))) func aBuildStepIsPublishedPromptlyAndAtMostOnceASecond() async throws {
    let rig = Rig()
    let gate = Gate()
    rig.engine.buildGate = gate
    rig.engine.buildProgress = [BuildProgress(step: 1, total: 5), BuildProgress(step: 2, total: 5),
                                BuildProgress(step: 3, total: 5)]
    rig.engine.lateBuildProgress = [BuildProgress(step: 4, total: 5)]
    let supervisor = rig.supervisor()
    _ = await supervisor.tick()
    await gate.reached()
    #expect(await until { await supervisor.tick().state == .preparing("Building the runner image: step 3 of 5.") })
    // The first step now, the next two together a second later.
    #expect(rig.wakes.all == [0, 1])

    rig.clock.advance(5)
    gate.open()
    #expect(await until { rig.wakes.all.count >= 3 })
    #expect(rig.wakes.all.prefix(3) == [0, 1, 0])
    #expect(await rig.launched(supervisor).state == .connecting)
}

@Test(.timeLimit(.minutes(1))) func theExportSaysTheImageIsFinishing() async throws {
    let rig = Rig()
    let gate = Gate()
    rig.engine.buildGate = gate
    rig.engine.buildProgress = [BuildProgress(step: 5, total: 7), BuildProgress.finishing(total: 7)]
    let supervisor = rig.supervisor()
    _ = await supervisor.tick()
    await gate.reached()
    var state = await supervisor.tick().state
    let shown = await until {
        state = await supervisor.tick().state
        return state == .preparing("Finishing the runner image.")
    }
    #expect(shown, "\(state)")
    gate.open()
    #expect(await rig.launched(supervisor).state == .connecting)
}

@Test(.timeLimit(.minutes(1))) func aFailedAskAfterConnectingIsTriedAgainAtTheNextTick() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    await rig.connect()
    guard case .success(let online?) = rig.github.runnerResult else { Issue.record("not registered"); return }
    rig.github.runnerAnswers = [.failure(.transport("The network connection was lost."))]
    let before = rig.github.runnerCalls
    let failed = await supervisor.tick()
    #expect(rig.github.runnerCalls == before + 1)
    #expect(failed.details.remote != .runner(online)) // still the answer from before it connected
    let fresh = await supervisor.tick() // asked again, once
    #expect(rig.github.runnerCalls == before + 2)
    #expect(fresh.details.remote == .runner(online))
    _ = await supervisor.tick()
    #expect(rig.github.runnerCalls == before + 2)
}

@Test(.timeLimit(.minutes(1))) func aBuildThatEndsAfterRemoveLeavesNoImage() async throws {
    let rig = Rig()
    let gate = Gate()
    rig.engine.buildGate = gate
    let supervisor = rig.supervisor()
    _ = await supervisor.tick()
    await gate.reached() // the first image is building
    #expect(try await supervisor.remove(deleteFolder: false) == .deregistered)
    gate.open()
    #expect(await until { rig.engine.calls.contains("deleteImage \(rig.image.tag)") })
    #expect(rig.engine.images.isEmpty)
    #expect(rig.github.jitCalls.isEmpty && rig.engine.runs.isEmpty)
    #expect(await supervisor.tick().state == .stopped)
}

@Test(.timeLimit(.minutes(1))) func aBusyContainerThatCannotBeFollowedIsAdoptedLaterNotDoubled() async throws {
    let rig = Rig()
    try await rig.engine.buildImage(tag: rig.image.tag, context: URL(fileURLWithPath: "/x"), arguments: [:])
    rig.engine.adopt(ContainerInfo(id: "busy", labels: [ContainerLabels.runner: rig.config.serviceLabel,
                                                        ContainerLabels.runnerID: "7"], state: .running))
    rig.github.runnerResult = .success(RemoteRunner(id: 7, name: "Mac-site", isOnline: true, busy: true))
    rig.engine.followError = .command("no such log")
    let supervisor = rig.supervisor()
    let tried = await until {
        _ = await supervisor.tick()
        return rig.engine.calls.contains("follow busy")
    }
    #expect(tried)
    let waiting = await supervisor.tick() // and it fails again
    if case .unknown(let said) = waiting.state {
        #expect(said.contains("busy"))
    } else {
        Issue.record("expected a passing problem, got \(waiting.state)")
    }
    #expect(waiting.details.isolated?.containerID == nil)
    #expect(rig.github.jitCalls.isEmpty && rig.engine.runs.isEmpty) // no second container
    #expect(rig.engine.live.count == 1)

    rig.engine.followError = nil
    let adopted = await rig.launched(supervisor)
    #expect(adopted.details.isolated?.containerID == "busy")
    #expect(adopted.state == .busy(job: nil))
    #expect(rig.github.jitCalls.isEmpty && rig.engine.runs.isEmpty)
    rig.engine.exit("busy", code: 0)
}

@Test(.timeLimit(.minutes(1))) func aContainerThatTookAJobDuringTheBuildIsKept() async {
    let rig = Rig()
    let gate = Gate()
    rig.engine.buildGate = gate
    rig.engine.adopt(ContainerInfo(id: "waiting", labels: [ContainerLabels.runner: rig.config.serviceLabel,
                                                           ContainerLabels.runnerID: "8"], state: .running))
    rig.github.runnerResult = .success(RemoteRunner(id: 8, name: "Mac-site", isOnline: true, busy: false))
    let supervisor = rig.supervisor()
    _ = await supervisor.tick() // GitHub says it waits; the image starts building after the relaunch
    await gate.reached()
    rig.github.runnerResult = .success(RemoteRunner(id: 8, name: "Mac-site", isOnline: true, busy: true))
    gate.open()
    let snapshot = await rig.launched(supervisor)
    #expect(snapshot.details.isolated?.containerID == "waiting")
    #expect(!rig.engine.calls.contains("stop waiting"))
    #expect(rig.github.deleted.isEmpty)
    rig.engine.exit("waiting", code: 0)
}

@Test(.timeLimit(.minutes(1))) func aPublicRepositorysForkPolicyIsInTheDetails() async {
    let rig = Rig()
    rig.github.repo = .success(RepoInfo(isPrivate: false))
    rig.github.forkPolicy = .success(.firstTimeContributorsNewToGitHub)
    let supervisor = rig.supervisor()
    let snapshot = await rig.launched(supervisor)
    #expect(snapshot.details.isolated?.forkApproval == .firstTimeContributorsNewToGitHub)
    #expect(rig.engine.live.count == 1) // an isolated runner serves a public repository
}

@Test(.timeLimit(.minutes(1))) func aPauseThatCouldNotStopTheWaitingContainerIsTriedAgain() async throws {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    await rig.connect()
    rig.engine.stopError = .command("the engine did not answer")
    await #expect(throws: EngineError.command("the engine did not answer")) { try await supervisor.stop() }
    #expect(rig.engine.live.count == 1)

    rig.engine.stopError = nil
    let paused = await supervisor.tick() // the supervisor tries the pause again
    #expect(rig.engine.live.isEmpty)
    #expect(rig.github.deleted == [101]) // with its registration
    #expect(paused.state == .stopped)
    #expect(rig.engine.runs.count == 1)
}

@Test(.timeLimit(.minutes(1))) func aRemoveThatCouldNotStopTheContainerLeavesARunnerResumeCanStart() async throws {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    await rig.connect()
    rig.engine.stopError = .command("the engine did not answer")
    await #expect(throws: EngineError.command("the engine did not answer")) {
        _ = try await supervisor.remove(deleteFolder: false)
    }

    rig.engine.stopError = nil
    let paused = await supervisor.tick() // paused, so its waiting container is stopped now
    #expect(paused.state == .stopped)
    #expect(rig.engine.live.isEmpty)
    #expect(rig.github.deleted == [101])

    try await supervisor.start() // Resume
    let resumed = await rig.launched(supervisor)
    #expect(resumed.details.isolated?.containerID == "helmr-acme-site-1a2b3c4d")
    #expect(rig.engine.runs.count == 2 && rig.engine.live.count == 1)
}

@Test(.timeLimit(.minutes(1))) func aPauseLeavesAContainerGitHubCallsBusy() async throws {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    await rig.connect()
    // GitHub has given it a job; the console has not said so yet.
    rig.github.runnerResult = .success(RemoteRunner(id: 101, name: "Mac-site", isOnline: true, busy: true))
    #expect(await supervisor.tick(forceRemote: true).state == .busy(job: nil))
    try await supervisor.stop()
    #expect(!rig.engine.calls.contains("stop helmr-acme-site-1a2b3c4d"))
    #expect(await supervisor.tick(forceRemote: true).state == .busy(job: nil)) // nor does a later check stop it
    #expect(!rig.engine.calls.contains("stop helmr-acme-site-1a2b3c4d"))
    #expect(rig.engine.live.count == 1)

    rig.github.runnerResult = .success(nil)
    rig.engine.exit("helmr-acme-site-1a2b3c4d", code: 0)
    #expect(await until { await supervisor.tick().state == .stopped })
    #expect(rig.engine.runs.count == 1)
}

/// Ticks until a container waits for a job and the engine has it, or the runner needs the user.
private func settled(_ rig: Rig, _ supervisor: IsolatedSupervisor) async -> Snapshot {
    var last = await supervisor.tick()
    let done = await until {
        last = await supervisor.tick()
        return (last.details.isolated?.containerID != nil && rig.engine.live.count == 1) || last.state.isAttention
    }
    #expect(done)
    return last
}

@Test(.timeLimit(.minutes(1))) func anEngineThatStoppedIsStartedAgainNotCountedAsFailures() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    await rig.connect()
    // The user quits the engine: the waiting container goes with it.
    rig.engine.running = false
    rig.github.runnerResult = .success(nil)
    rig.engine.exit("helmr-acme-site-1a2b3c4d", code: 137)

    let snapshot = await settled(rig, supervisor)
    #expect(snapshot.attention == nil)
    #expect(rig.engine.calls.filter { $0 == "start" }.count == 1) // the next preparation started it
    #expect(rig.engine.live.count == 1)
    #expect(rig.github.jitCalls.count <= 3) // the waiting one, at most one that met the stopped engine, the new one
}

@Test(.timeLimit(.minutes(1))) func anImageThatVanishedIsBuiltAgainNotCountedAsFailures() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    await rig.connect()
    // The image store is pruned while the container waits; then the container ends.
    rig.engine.images = []
    rig.github.runnerResult = .success(nil)
    rig.engine.exit("helmr-acme-site-1a2b3c4d", code: 0)

    let snapshot = await settled(rig, supervisor)
    #expect(snapshot.attention == nil)
    #expect(rig.engine.builds.count == 2) // built again
    #expect(rig.engine.live.count == 1)
}

@Test(.timeLimit(.minutes(1))) func tryAgainStartsAnEngineThatStoppedAfterTheRunnerNeededTheUser() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    for _ in 1...3 { // three containers that never connect
        rig.clock.advance(IsolatedSupervisor.connectTimeout + 1)
        _ = await supervisor.tick()
    }
    #expect(await supervisor.tick().attention == .containerFailing)
    rig.engine.running = false // and then the engine stops

    let registrations = rig.github.jitCalls.count
    _ = await supervisor.reRegisterNow() // Try Again
    let snapshot = await settled(rig, supervisor)
    #expect(snapshot.attention == nil)
    #expect(rig.engine.calls.filter { $0 == "start" }.count == 1)
    #expect(rig.github.jitCalls.count == registrations + 1) // none spent on the stopped engine
}

@Test(.timeLimit(.minutes(1))) func aNameHelmrIssuedThatIsStillOnlineOrNoLongerListedIsTriedAgain() async throws {
    let rig = Rig()
    _ = await rig.launched(rig.supervisor()) // runner 101
    for container in rig.engine.all { // Helmr closes, and its container goes meanwhile
        try await rig.engine.stop(container.id)
        try await rig.engine.delete(container.id)
    }
    // GitHub still shows runner 101 online for a while after its container went.
    rig.github.runnerResult = .success(RemoteRunner(id: 101, name: "Mac-site", isOnline: true, busy: false))
    rig.github.jitAnswers = [.failure(.http(409))]
    let supervisor = rig.supervisor()
    var last = await supervisor.tick()
    #expect(await until {
        last = await supervisor.tick()
        return rig.github.jitCalls.count == 2
    })
    #expect(last.attention == nil)
    if case .unknown = last.state {} else { Issue.record("expected a passing problem, got \(last.state)") }
    #expect(rig.github.deleted.isEmpty) // an online runner is never deleted

    // A 409, then GitHub no longer lists the name: also a passing problem.
    rig.github.runnerResult = .success(nil)
    rig.github.jitAnswers = [.failure(.http(409))]
    last = await supervisor.tick()
    #expect(rig.github.jitCalls.count == 3)
    #expect(last.attention == nil)
    if case .unknown = last.state {} else { Issue.record("expected a passing problem, got \(last.state)") }

    let next = await supervisor.tick() // the next check asks again, and GitHub agrees
    #expect(next.details.isolated?.containerID == "helmr-acme-site-1a2b3c4d")
    #expect(rig.engine.live.count == 1 && rig.github.deleted.isEmpty)
}

// MARK: Image sweep

@Test(.timeLimit(.minutes(1))) func aRunnerImageLeftFromAnEarlierSessionGoesAfterReconcile() async {
    let rig = Rig()
    let leftover = "helmr-runner:2.300.0-0123456789ab"
    rig.engine.images = [leftover, "alpine:3.20", "helmr-runner-extra:1.0"]
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    #expect(rig.engine.images == [rig.image.tag, "alpine:3.20", "helmr-runner-extra:1.0"]) // never another repository's
    #expect(rig.engine.runs.first?.labels[ContainerLabels.image] == rig.image.tag)

    // Listing fails: a passing problem, never attention, and the runner works on.
    let failing = Rig()
    failing.engine.imageListError = .command("the engine did not answer")
    let snapshot = await failing.launched(failing.supervisor())
    #expect(snapshot.attention == nil)
    #expect(failing.engine.live.count == 1)
}

@Test(.timeLimit(.minutes(1))) func anImageAnotherRunnerHoldsOrAContainerStartedFromIsKept() async {
    let a = Rig()
    let b = Rig(repo: "Other", sharingEngineWith: a)
    let heldByB = "helmr-runner:2.301.0-0123456789ab"
    let stoppedFrom = "helmr-runner:2.302.0-0123456789ab"
    let busyFrom = "helmr-runner:2.303.0-0123456789ab"
    let leftover = "helmr-runner:2.300.0-0123456789ab"
    a.engine.images = [heldByB, stoppedFrom, busyFrom, leftover]
    _ = await a.images.use(heldByB, runner: b.config.serviceLabel, engineKey: a.engineKey)
    let third = "actions.runner.acme-third.Mac-third"
    a.engine.adopt(ContainerInfo(id: "third-stopped", labels: [ContainerLabels.runner: third, ContainerLabels.image: stoppedFrom],
                                 state: .exited(0)))
    a.engine.adopt(ContainerInfo(id: "third-busy", labels: [ContainerLabels.runner: third, ContainerLabels.image: busyFrom],
                                 state: .running))
    let supervisor = a.supervisor()
    _ = await a.launched(supervisor)
    #expect(a.engine.images == [a.image.tag, heldByB, stoppedFrom, busyFrom])

    // A container Helmr made before it labelled images: what it started from is unknown, so nothing goes.
    await a.connect()
    a.engine.images.insert(leftover)
    a.engine.adopt(ContainerInfo(id: "unlabelled", labels: [ContainerLabels.runner: third], state: .running))
    a.github.runnerResult = .success(nil)
    a.engine.exit("helmr-acme-site-1a2b3c4d", code: 0)
    #expect(await until {
        _ = await supervisor.tick()
        return a.engine.runs.count == 2
    })
    #expect(a.engine.images.contains(leftover))
}

/// A stopped probe with Helmr's runner label and no image label, started from alpine, once blocked
/// every sweep. The engine says what each container started from; the label is only a fallback.
@Test(.timeLimit(.minutes(1))) func theImageTheEngineReportsDecidesWhatAContainerKeeps() async {
    let rig = Rig()
    let leftover = "helmr-runner:2.300.0-0123456789ab"
    let keptFrom = "helmr-runner:2.302.0-0123456789ab"
    let labelledOnly = "helmr-runner:2.303.0-0123456789ab"
    rig.engine.images = [leftover, keptFrom, labelledOnly, "alpine:3.20"]
    rig.engine.adopt(ContainerInfo(id: "helmr-probe", labels: [ContainerLabels.runner: "probe"], state: .exited(4),
                                   image: "alpine:3.20"))
    let third = "actions.runner.acme-third.Mac-third"
    rig.engine.adopt(ContainerInfo(id: "third-stopped", labels: [ContainerLabels.runner: third], state: .exited(0),
                                   image: keptFrom))
    rig.engine.adopt(ContainerInfo(id: "third-old", labels: [ContainerLabels.runner: third, ContainerLabels.image: labelledOnly],
                                   state: .exited(0)))
    // The engine names it in a spelling that matches no tag: the label still keeps its tag.
    let alsoLabelled = "helmr-runner:2.304.0-0123456789ab"
    rig.engine.images.insert(alsoLabelled)
    rig.engine.adopt(ContainerInfo(id: "third-elsewhere", labels: [ContainerLabels.runner: third, ContainerLabels.image: alsoLabelled],
                                   state: .exited(0), image: "registry.example.com/helmr-runner:2.304.0-0123456789ab"))
    _ = await rig.launched(rig.supervisor())
    #expect(rig.engine.images == [rig.image.tag, keptFrom, labelledOnly, alsoLabelled, "alpine:3.20"])
}

@Test(.timeLimit(.minutes(1))) func anAdoptedContainersImageIsHeldUntilItEnds() async {
    let rig = Rig()
    let old = "helmr-runner:2.300.0-0123456789ab"
    rig.engine.images = [old]
    rig.engine.adopt(ContainerInfo(id: "busy", labels: [ContainerLabels.runner: rig.config.serviceLabel,
                                                        ContainerLabels.runnerID: "7", ContainerLabels.image: old],
                                   state: .running))
    rig.github.runnerResult = .success(RemoteRunner(id: 7, name: "Mac-site", isOnline: true, busy: true))
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    #expect(rig.engine.images == [old, rig.image.tag])
    #expect(await rig.images.held(engineKey: rig.engineKey) == [old, rig.image.tag])

    rig.engine.exit("busy", code: 0)
    rig.github.runnerResult = .success(nil)
    #expect(await until { await supervisor.tick().details.isolated?.containerID == "helmr-acme-site-1a2b3c4d" })
    #expect(rig.engine.images == [rig.image.tag]) // its container is gone, and the next one started from the new image
}

// MARK: Confirming an end

@Test(.timeLimit(.minutes(1))) func aCLIThatEndsWhileItsContainerRunsIsFollowedAgain() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    let id = "helmr-acme-site-1a2b3c4d"
    _ = await rig.launched(supervisor)
    await rig.connect()
    _ = await supervisor.tick(forceRemote: true)
    rig.engine.latest?.end(1) // the engine CLI dies; its container waits on
    #expect(await until {
        _ = await supervisor.tick()
        return rig.engine.calls.contains("follow \(id)")
    })
    let waiting = await supervisor.tick()
    #expect(waiting.state == .online)
    #expect(waiting.details.isolated?.containerID == id)
    #expect(!rig.engine.calls.contains("delete \(id)") && rig.github.deleted.isEmpty)
    #expect(rig.engine.runs.count == 1 && rig.engine.live.count == 1)

    // The log is printed again from the start; then the container takes a job.
    rig.engine.latest?.emit("√ Connected to GitHub")
    rig.engine.latest?.emit("2026-12-05 10:00:00Z: Listening for Jobs")
    _ = rig.feed.poll()
    await rig.runs("build")
    #expect(rig.feed.poll().events == [.jobStarted("build")]) // read once
    #expect(await supervisor.tick().state == .busy(job: "build"))

    // It exits for real: the follow ends with 0, and the engine says 3.
    rig.github.runnerResult = .success(nil)
    rig.engine.exit(id, code: 3)
    #expect(await until { await supervisor.tick().details.isolated?.containerExitCode == 3 })
    #expect(rig.engine.calls.contains("delete \(id)"))
    #expect(rig.engine.runs.count == 2)
}

@Test(.timeLimit(.minutes(1))) func anEndTheEngineCannotConfirmIsFinishedAsBefore() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    let id = "helmr-acme-site-1a2b3c4d"
    _ = await rig.launched(supervisor)
    await rig.connect()
    rig.engine.inspectError = .command("the engine did not answer")
    rig.github.runnerResult = .success(nil)
    rig.engine.exit(id, code: 0)
    #expect(await until { await supervisor.tick().details.isolated?.containerExitCode == 0 })
    #expect(rig.engine.calls.contains("delete \(id)")) // finished as before, with the CLI's code
    #expect(!rig.engine.calls.contains("follow \(id)"))
}

@Test(.timeLimit(.minutes(1))) func aRunningContainerThatCannotBeFollowedAgainIsFoundAgainAsAfterARelaunch() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    let id = "helmr-acme-site-1a2b3c4d"
    _ = await rig.launched(supervisor)
    await rig.connect()
    _ = await supervisor.tick(forceRemote: true)
    rig.engine.followError = .command("no such log")
    rig.engine.latest?.end(1) // the CLI dies, and the waiting container cannot be followed
    #expect(await until {
        _ = await supervisor.tick()
        return rig.engine.runs.count == 2
    })
    // GitHub calls it waiting: it is stopped with its registration, and a fresh one waits instead.
    let calls = rig.engine.calls
    #expect(calls.contains("follow \(id)") && calls.contains("stop \(id)"))
    #expect(rig.github.deleted == [101])
    #expect(rig.engine.live.count == 1)
}

// MARK: Bounded waits

@Test(.timeLimit(.minutes(1))) func pauseAndRemoveReturnWhenTheEngineNeverSaysTheContainerEnded() async throws {
    let rig = Rig()
    rig.engine.followEndsWhenContainerExits = false
    let limits = Wakes()
    // The bound runs out at once: the watcher below never ends by itself.
    let supervisor = rig.supervisor(timeout: { limits.add($0) })
    let id = "helmr-acme-site-1a2b3c4d"
    _ = await rig.launched(supervisor)
    await rig.connect()
    _ = await supervisor.tick(forceRemote: true)
    rig.engine.latest?.end(1) // the CLI dies; the container is followed again, and inspected to see it end
    #expect(await until {
        _ = await supervisor.tick()
        return rig.engine.calls.contains("follow \(id)")
    })
    let follow = try #require(rig.engine.attachment(id))
    rig.engine.inspectError = .command("the engine did not answer")

    try await supervisor.stop() // returns, though the engine never says the container ended
    #expect(rig.engine.calls.contains("stop \(id)"))
    #expect(follow.detached)
    #expect(limits.all == [2 * IsolatedSupervisor.reattachPoll])
    #expect(await until { await supervisor.tick().details.isolated?.containerID == nil }) // the turn was released
    #expect(await supervisor.tick().state == .stopped)
    #expect(rig.github.deleted == [101])

    // Remove, with an adopted container on the same engine.
    let other = Rig()
    other.engine.followEndsWhenContainerExits = false
    try await other.engine.buildImage(tag: other.image.tag, context: URL(fileURLWithPath: "/x"), arguments: [:])
    other.engine.adopt(ContainerInfo(id: "busy", labels: [ContainerLabels.runner: other.config.serviceLabel,
                                                         ContainerLabels.runnerID: "7"], state: .running))
    other.github.runnerResult = .success(RemoteRunner(id: 7, name: "Mac-site", isOnline: true, busy: true))
    let removing = other.supervisor(timeout: { _ in })
    _ = await other.launched(removing)
    other.engine.inspectError = .command("the engine did not answer")
    #expect(try await removing.remove(deleteFolder: false) == .deregistered)
    #expect(other.engine.attachment("busy")?.detached == true)
    #expect(other.engine.all.isEmpty)
    #expect(Set(other.github.deleted) == [7])
}

// MARK: Pause asks GitHub first

@Test(.timeLimit(.minutes(1))) func pauseAsksGitHubBeforeStoppingAWaitingContainer() async throws {
    let rig = Rig()
    let supervisor = rig.supervisor()
    let id = "helmr-acme-site-1a2b3c4d"
    _ = await rig.launched(supervisor)
    await rig.connect()
    #expect(await supervisor.tick(forceRemote: true).state == .online) // the cached answer: waiting
    // GitHub gives it a job; neither the console nor a check has said so yet.
    rig.github.runnerResult = .success(RemoteRunner(id: 101, name: "Mac-site", isOnline: true, busy: true))
    try await supervisor.stop()
    #expect(!rig.engine.calls.contains("stop \(id)"))
    #expect(rig.engine.live.count == 1)

    // GitHub out of reach: the cached answer decides, and it says busy now.
    rig.github.runnerResult = .failure(.transport("offline"))
    try await supervisor.stop()
    #expect(!rig.engine.calls.contains("stop \(id)"))

    rig.github.runnerResult = .success(nil)
    rig.engine.exit(id, code: 0)
    #expect(await until { await supervisor.tick().state == .stopped })
}

// MARK: A flapping engine

@Test(.timeLimit(.minutes(1))) func anEngineThatKeepsStoppingBeforeAContainerConnectsNeedsTheUser() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    let id = "helmr-acme-site-1a2b3c4d"
    /// The engine stops before the waiting container connects; the runner starts it again.
    func engineDies() async -> Snapshot {
        rig.engine.running = false
        rig.github.runnerResult = .success(nil)
        rig.engine.exit(id, code: 137)
        return await settled(rig, supervisor)
    }
    _ = await rig.launched(supervisor)
    #expect(await engineDies().attention == nil)
    #expect(await engineDies().attention == nil)

    // A container connects: the count starts again.
    await rig.connect()
    _ = await supervisor.tick(forceRemote: true)
    await rig.runs("build")
    rig.github.runnerResult = .success(nil)
    rig.engine.exit(id, code: 0)
    _ = await settled(rig, supervisor)
    #expect(await engineDies().attention == nil)
    #expect(await engineDies().attention == nil)
    let third = await engineDies()
    #expect(third.attention == .engineNotRunning)
    #expect(rig.engine.calls.filter { $0 == "start" }.count == 4) // not a fifth time
    #expect(rig.engine.live.isEmpty)
}

// MARK: Quitting

@Test(.timeLimit(.minutes(1))) func detachingOnQuitLeavesTheContainersRunning() async throws {
    let rig = Rig()
    try await rig.engine.buildImage(tag: rig.image.tag, context: URL(fileURLWithPath: "/x"), arguments: [:])
    rig.engine.adopt(ContainerInfo(id: "busy", labels: [ContainerLabels.runner: rig.config.serviceLabel,
                                                        ContainerLabels.runnerID: "7"], state: .running))
    rig.github.runnerResult = .success(RemoteRunner(id: 7, name: "Mac-site", isOnline: true, busy: true))
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    let follow = try #require(rig.engine.attachment("busy"))

    supervisor.detachAll() // synchronous: applicationWillTerminate cannot wait
    #expect(follow.detached)
    _ = await supervisor.tick(forceRemote: true) // the end of the CLI is not taken for the container's
    #expect(rig.engine.live.map(\.id) == ["busy"])
    #expect(rig.engine.calls.filter { $0.hasPrefix("stop ") || $0.hasPrefix("delete ") || $0.hasPrefix("run ") }.isEmpty)
    #expect(rig.engine.calls.filter { $0 == "follow busy" }.count == 1) // nor followed again
    #expect(rig.github.deleted.isEmpty)
}

@Test(.timeLimit(.minutes(1))) func theDyingCLIsOwnErrorDoesNotHideTheJobAfterAFollowAgain() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    let id = "helmr-acme-site-1a2b3c4d"
    _ = await rig.launched(supervisor)
    await rig.connect()
    _ = await supervisor.tick(forceRemote: true)
    rig.engine.latest?.fail(1, saying: "error waiting for container: unexpected EOF")
    #expect(await until {
        _ = await supervisor.tick()
        return rig.engine.calls.contains("follow \(id)")
    })
    rig.engine.latest?.emit("√ Connected to GitHub") // the log, printed again
    rig.engine.latest?.emit("2026-12-05 10:00:00Z: Listening for Jobs")
    await rig.runs("build") // the next line the container prints
    #expect(await supervisor.tick().state == .busy(job: "build"))
    rig.github.runnerResult = .success(nil)
    rig.engine.exit(id, code: 0)
}

@Test(.timeLimit(.minutes(1))) func aFollowThatEndsAtOnceIsNotStartedAgainAtEveryWake() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    let id = "helmr-acme-site-1a2b3c4d"
    func follows() -> Int { rig.engine.calls.filter { $0 == "follow \(id)" }.count }
    _ = await rig.launched(supervisor)
    await rig.connect()
    _ = await supervisor.tick(forceRemote: true)
    rig.engine.latest?.end(1) // the CLI dies; the container runs on
    #expect(await until {
        _ = await supervisor.tick()
        return follows() == 1
    })
    let endsBefore = rig.wakes.all.filter { $0 == 0 }.count
    rig.engine.attachment(id)?.end(1) // and the follow ends at once, the container still running
    rig.clock.advance(1)
    #expect(await until { rig.wakes.all.filter { $0 == 0 }.count > endsBefore }) // its end asks for a check
    for _ in 0..<20 { _ = await supervisor.tick() }
    #expect(follows() == 1) // not at every wake
    #expect(rig.wakes.all.contains(IsolatedSupervisor.reattachPoll))
    #expect(await supervisor.tick().details.isolated?.containerID == id)
    #expect(rig.engine.runs.count == 1)

    rig.clock.advance(IsolatedSupervisor.reattachPoll)
    _ = await supervisor.tick()
    #expect(follows() == 2) // a while later, it is followed again

    // Its follow ends at once again, and Helmr stops it meanwhile: its end is not put off.
    let putOff = rig.wakes.all.filter { $0 == IsolatedSupervisor.reattachPoll }.count
    rig.engine.attachment(id)?.end(1)
    rig.clock.advance(1)
    #expect(await until {
        _ = await supervisor.tick()
        return rig.wakes.all.filter { $0 == IsolatedSupervisor.reattachPoll }.count > putOff
    })
    try? await supervisor.stop()
    #expect(rig.engine.live.isEmpty)
    #expect(await supervisor.tick().state == .stopped)
}

@Test(.timeLimit(.minutes(1))) func anEndWithoutTheEnginesExitCodeKeepsTheCLIs() async {
    let rig = Rig()
    rig.engine.followEndsWhenContainerExits = false
    rig.engine.inspectReportsExitCodes = false // as Apple's container
    let supervisor = rig.supervisor()
    let id = "helmr-acme-site-1a2b3c4d"
    _ = await rig.launched(supervisor)
    await rig.connect()
    _ = await supervisor.tick(forceRemote: true)
    rig.engine.latest?.end(7) // the run CLI ends with the container's code, just before the engine says it exited
    #expect(await until {
        _ = await supervisor.tick()
        return rig.engine.calls.contains("follow \(id)")
    })
    rig.github.runnerResult = .success(nil)
    rig.engine.exit(id, code: 7)
    #expect(await until { await supervisor.tick().details.isolated?.containerExitCode == 7 })
}

// MARK: A container that stops during a job

private func answer(_ snapshot: Snapshot) -> Answer {
    AnswerBuilder.answer(for: snapshot.state, context: AnswerContext(
        job: nil, repairedAt: nil, now: Date(), onACPower: true, keepsAwakeOnBattery: false, formatTime: { _ in "" },
        attention: snapshot.attention, isolated: snapshot.details.isolated))
}

@Test(.timeLimit(.minutes(1))) func aContainerThatStopsDuringAJobWaitsForGitHubToGiveUpOnIt() async {
    let rig = Rig()
    let supervisor = rig.supervisor()
    let id = "helmr-acme-site-1a2b3c4d"
    _ = await rig.launched(supervisor)
    await rig.connect()
    await rig.runs("build")
    // The container dies mid-job. GitHub keeps the job in progress and lists the runner offline and
    // busy, and refuses to delete a runner that still has a job.
    rig.github.runnerResult = .success(RemoteRunner(id: 101, name: "Mac-site", isOnline: false, busy: true))
    rig.github.deleteError = .http(422)
    let deletes = Wakes()
    rig.github.duringDelete = { deletes.add(1) }
    rig.github.jitAnswers = [.failure(.http(409)), .failure(.http(409))]
    let zeroWakes = rig.wakes.all.filter { $0 == 0 }.count
    rig.engine.exit(id, code: 137)
    #expect(await until { rig.wakes.all.filter { $0 == 0 }.count > zeroWakes })

    let waiting = await supervisor.tick()
    #expect(rig.github.jitCalls.count == 2)
    #expect(deletes.all.count == 1) // the ended container's own delete; none for the name GitHub holds
    #expect(waiting.state == .preparing(IsolatedSupervisor.lostJobWait))
    #expect(waiting.attention == nil)
    #expect(waiting.details.isolated?.waitingForLostJob == true)
    #expect(waiting.details.isolated?.passingProblem == nil)
    #expect(waiting.events == [.containerStoppedDuringJob])
    let shown = answer(waiting)
    #expect(shown == Answer(tone: .working, headline: "Not yet", reason: IsolatedSupervisor.lostJobWait, fix: nil,
                            waitsForNow: true))

    // The next check asks again: the same wait, recorded once.
    let again = await supervisor.tick()
    #expect(rig.github.jitCalls.count == 3)
    #expect(again.state == .preparing(IsolatedSupervisor.lostJobWait))
    #expect(again.events.isEmpty)
    #expect(deletes.all.count == 1)

    // GitHub gives up on the job and frees the name: the next check starts a container.
    rig.github.deleteError = nil
    rig.github.runnerResult = .success(nil)
    let next = await supervisor.tick()
    #expect(next.details.isolated?.containerID == id)
    #expect(next.state == .connecting)
    #expect(next.details.isolated?.waitingForLostJob == false)
    #expect(rig.engine.live.count == 1 && rig.engine.runs.count == 2)
}

@Test(.timeLimit(.minutes(1))) func aRegistrationGitHubWillNotDeleteYetIsTheSameWait() async throws {
    let rig = Rig()
    _ = await rig.launched(rig.supervisor()) // runner 101
    // Helmr closes, and its container dies meanwhile, during a job. GitHub lists runner 101 offline
    // and idle, but will not delete it until it gives up on the job.
    for container in rig.engine.all {
        try await rig.engine.stop(container.id)
        try await rig.engine.delete(container.id)
    }
    rig.github.runnerResult = .success(RemoteRunner(id: 101, name: "Mac-site", isOnline: false, busy: false))
    rig.github.deleteError = .http(422)
    rig.github.jitAnswers = [.failure(.http(409))]
    let supervisor = rig.supervisor() // the same home: Helmr after a relaunch
    var waiting = await supervisor.tick()
    #expect(await until {
        waiting = await supervisor.tick()
        return rig.github.jitCalls.count == 2
    })
    #expect(waiting.state == .preparing(IsolatedSupervisor.lostJobWait))
    #expect(waiting.attention == nil && waiting.details.isolated?.passingProblem == nil)
    #expect(waiting.events == [.containerStoppedDuringJob])
    #expect(answer(waiting).tone != .unknown && answer(waiting).fix == nil)
    #expect(rig.engine.live.isEmpty)

    rig.github.deleteError = nil
    rig.github.runnerResult = .success(nil)
    let next = await supervisor.tick()
    #expect(next.details.isolated?.containerID == "helmr-acme-site-1a2b3c4d")
    #expect(rig.engine.runs.last?.labels[ContainerLabels.runnerID] == "103")
}

// MARK: An adopted container's later output

/// The pre-quit log of a container a relaunched Helmr adopts, as the engine prints it again.
private let preQuitLines = [
    "√ Connected to GitHub",
    "Current runner version: '2.338.2'",
    "2026-12-06 02:28:40Z: Listening for Jobs",
    "2026-12-06 02:28:45Z: Running job: long-to-cancel",
]
/// What the container prints after Helmr adopted it.
private let afterAdoptionLines = [
    "2026-12-06 02:30:09Z: Job long-to-cancel completed with result: Canceled",
    "√ Removed .credentials",
]

private func adoptedRig(file: URL, previous: URL) async throws -> (Rig, IsolatedSupervisor) {
    let rig = Rig(feed: ConsoleFeed(file: file, previousFile: previous))
    rig.engine.followEndsWhenContainerExits = false // as Apple's container
    rig.engine.inspectReportsExitCodes = false
    try await rig.engine.buildImage(tag: rig.image.tag, context: URL(fileURLWithPath: "/x"), arguments: [:])
    // What the Helmr before the relaunch wrote for this container.
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try ([""] + preQuitLines).map { $0 + "\n" }.joined().write(to: file, atomically: true, encoding: .utf8)
    rig.engine.adopt(ContainerInfo(id: "busy", labels: [ContainerLabels.runner: rig.config.serviceLabel,
                                                        ContainerLabels.runnerID: "7"], state: .running))
    rig.github.runnerResult = .success(RemoteRunner(id: 7, name: "Mac-site", isOnline: true, busy: true))
    let supervisor = rig.supervisor()
    #expect(await rig.launched(supervisor).details.isolated?.containerID == "busy")
    return (rig, supervisor)
}

private func lines(_ url: URL) -> [String] {
    ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: false)
        .dropLast().map(String.init)
}

@Test(.timeLimit(.minutes(1))) func anAdoptedContainersLaterOutputReachesItsLogAndTheHistory() async throws {
    let logs = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-adopt-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: logs) }
    let file = logs.appendingPathComponent("container.log"), previous = logs.appendingPathComponent("container.previous.log")
    let (rig, supervisor) = try await adoptedRig(file: file, previous: previous)
    let follow = try #require(rig.engine.attachment("busy"))
    for line in preQuitLines { follow.emit(line) } // the engine prints the log from the start
    for line in afterAdoptionLines { follow.emit(line) } // then what the container prints next
    #expect(await until { lines(file).count == preQuitLines.count + afterAdoptionLines.count })
    #expect(lines(file) == preQuitLines + afterAdoptionLines)
    #expect(rig.feed.poll().events == [.listening, .jobStarted("long-to-cancel"), .jobCompleted("long-to-cancel", result: "Canceled")])

    // It exits; the next container's log starts, and this one's is kept whole.
    rig.github.runnerResult = .success(nil)
    rig.engine.exit("busy", code: 0)
    #expect(await until { await supervisor.tick().details.isolated?.containerID == "helmr-acme-site-1a2b3c4d" })
    #expect(lines(previous) == preQuitLines + afterAdoptionLines)
}

@Test(.timeLimit(.minutes(1))) func anAdoptedContainersFollowThatEndsWhileItRunsIsFollowedAgain() async throws {
    let logs = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-adopt-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: logs) }
    let file = logs.appendingPathComponent("container.log"), previous = logs.appendingPathComponent("container.previous.log")
    let (rig, supervisor) = try await adoptedRig(file: file, previous: previous)
    func follows() -> Int { rig.engine.calls.filter { $0 == "follow busy" }.count }
    let first = try #require(rig.engine.attachment("busy"))
    for line in preQuitLines { first.emit(line) }
    #expect(await until { rig.feed.snapshot.currentJob == "long-to-cancel" })
    first.end(0) // `logs --follow` ends by itself; the container runs on
    #expect(await until {
        _ = await supervisor.tick()
        return follows() == 2
    })
    #expect(first.detached) // the ended follow is let go, as at every other end
    let second = try #require(rig.engine.attachment("busy"))
    for line in preQuitLines + afterAdoptionLines { second.emit(line) } // the log again, then the new lines
    #expect(await until { lines(file).count == preQuitLines.count + afterAdoptionLines.count })
    #expect(lines(file) == preQuitLines + afterAdoptionLines) // each line once
    #expect(rig.feed.poll().events == [.listening, .jobStarted("long-to-cancel"), .jobCompleted("long-to-cancel", result: "Canceled")])
    #expect(rig.engine.runs.isEmpty) // never a second container beside it

    rig.github.runnerResult = .success(nil)
    rig.engine.exit("busy", code: 0)
    #expect(await until { await supervisor.tick().details.isolated?.containerID == "helmr-acme-site-1a2b3c4d" })
}

@Test(.timeLimit(.minutes(1))) func aBusyRunnerHelmrDidNotIssueStillNeedsTheUser() async {
    let rig = Rig()
    // GitHub lists a busy runner with this name that Helmr never issued: not a lost job of Helmr's.
    rig.github.runnerResult = .success(RemoteRunner(id: 55, name: "Mac-site", isOnline: false, busy: true))
    rig.github.jitAnswers = [.failure(.http(409))]
    let deletes = Wakes()
    rig.github.duringDelete = { deletes.add(1) }
    let blocked = await rig.launched(rig.supervisor())
    #expect(blocked.attention == .repairFailed)
    #expect(blocked.details.isolated?.waitingForLostJob == false)
    #expect(blocked.events.isEmpty)
    #expect(deletes.all.isEmpty) // never someone else's runner
}

// MARK: Containers of runners Helmr no longer stores

/// A runner removed while its engine was stopped left an exited container. Once no stored runner
/// has its label, the next sweep on that engine deletes it, and then the image it held. Running
/// containers, and containers labelled with anything but a runner's service label, stay.
@Test(.timeLimit(.minutes(1))) func exitedContainersOfRunnersNoLongerStoredAreDeletedWithTheirImages() async throws {
    let rig = Rig()
    let oldTag = RunnerImage(runnerVersion: "2.300.0", containerfile: rig.containerfile).tag
    let otherTag = RunnerImage(runnerVersion: "2.301.0", containerfile: rig.containerfile).tag
    for tag in [oldTag, otherTag] {
        try await rig.engine.buildImage(tag: tag, context: URL(fileURLWithPath: "/x"), arguments: [:])
    }
    rig.engine.adopt(ContainerInfo(id: "helmr-acme-old-1", labels: [ContainerLabels.runner: "actions.runner.acme-Old.Mac-old",
                                                                    ContainerLabels.image: oldTag],
                                   state: .exited(0), image: oldTag))
    rig.engine.adopt(ContainerInfo(id: "helmr-probe", labels: [ContainerLabels.runner: "probe"], state: .exited(0),
                                   image: "alpine"))
    rig.engine.adopt(ContainerInfo(id: "helmr-acme-gone-2", labels: [ContainerLabels.runner: "actions.runner.acme-Gone.Mac-gone",
                                                                     ContainerLabels.image: otherTag],
                                   state: .running, image: otherTag))
    let own = rig.config.serviceLabel
    let supervisor = rig.supervisor(isStored: { $0 == own })
    _ = await rig.launched(supervisor)
    let ids = Set(rig.engine.all.map(\.id))
    #expect(!ids.contains("helmr-acme-old-1"))
    #expect(ids.contains("helmr-probe")) // not a runner's label: never Helmr's to delete
    #expect(ids.contains("helmr-acme-gone-2")) // running: never deleted
    #expect(!rig.engine.images.contains(oldTag))
    #expect(rig.engine.images.contains(otherTag))
}

/// While every label counts as stored, as for a runner set up by an older Helmr with no word on
/// that, nothing of another runner is deleted.
@Test(.timeLimit(.minutes(1))) func exitedContainersOfStoredRunnersStay() async throws {
    let rig = Rig()
    let oldTag = RunnerImage(runnerVersion: "2.300.0", containerfile: rig.containerfile).tag
    try await rig.engine.buildImage(tag: oldTag, context: URL(fileURLWithPath: "/x"), arguments: [:])
    rig.engine.adopt(ContainerInfo(id: "helmr-acme-old-1", labels: [ContainerLabels.runner: "actions.runner.acme-Old.Mac-old",
                                                                    ContainerLabels.image: oldTag],
                                   state: .exited(0), image: oldTag))
    let supervisor = rig.supervisor()
    _ = await rig.launched(supervisor)
    #expect(rig.engine.all.contains { $0.id == "helmr-acme-old-1" })
    #expect(rig.engine.images.contains(oldTag))
}

/// Remove ends with a sweep, so a runner image no runner holds goes with the last runner, even one
/// that never prepared.
@Test(.timeLimit(.minutes(1))) func removeSweepsRunnerImagesNoRunnerUses() async throws {
    let rig = Rig()
    let oldTag = RunnerImage(runnerVersion: "2.300.0", containerfile: rig.containerfile).tag
    try await rig.engine.buildImage(tag: oldTag, context: URL(fileURLWithPath: "/x"), arguments: [:])
    // Paused at launch, and never checked: it never reconciled, so nothing swept before.
    let supervisor = rig.supervisor(paused: true)
    #expect(try await supervisor.remove(deleteFolder: false) == .deregistered)
    #expect(!rig.engine.images.contains(oldTag))
    #expect(rig.engine.calls.contains("deleteImage \(oldTag)"))
}
