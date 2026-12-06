import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

/// Waits, up to about two seconds, until `condition` holds.
private func until(_ condition: () async -> Bool) async {
    for _ in 0..<2000 {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(1))
    }
}

@Test(.timeLimit(.minutes(1))) func theFleetRunsAnIsolatedRunnerBesideARunnerOnThisMac() async throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-fleet-iso-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    let paths = HelmrPaths(home: home)
    let history = HistoryStore(fileURL: paths.historyFile)
    let site = RunnerConfig(owner: "acme", repo: "site", runnerName: "Mac-site", labels: ["site"],
                            kind: .isolated(IsolatedSettings(engine: .dockerDesktop)))
    let widget = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])
    let siteHub = FakeGitHub()
    siteHub.runnerResult = .success(nil)
    siteHub.currentJobResult = JobLink(name: "build", url: URL(string: "https://github.com/acme/site/actions/runs/1/job/2")!,
                                       runNumber: 1, branch: "main")
    let engine = FakeContainerEngine(kind: .dockerDesktop)
    let service = FakeService()
    let fleet = Fleet(FleetEnvironment(
        paths: paths, service: service, registrar: FakeRegistrar(), history: history,
        makeGitHub: { $0.slug == site.slug ? siteHub : FakeGitHub() }, watchEvents: false,
        makeEngine: { _ in engine }, containerfile: "FROM ubuntu:24.04\n"))
    await fleet.add(widget, paused: false, watchQueue: false)
    await fleet.add(site, paused: false, watchQueue: false)

    func status() async -> RunnerStatus? { await fleet.statuses().first { $0.config == site } }
    await until {
        await fleet.refresh(site.serviceLabel)
        return await status()?.details.isolated?.containerID != nil
    }
    #expect(await status()?.runnerVersion == "2.338.2")
    #expect(await status()?.details.pid == nil)
    #expect(service.calls.isEmpty) // no launch agent for an isolated runner; the host runner is never refreshed here

    engine.latest?.emit("2026-12-05 10:00:00Z: Listening for Jobs")
    engine.latest?.emit("2026-12-05 10:01:00Z: Running job: build")
    await until {
        await fleet.refresh(site.serviceLabel)
        return await status()?.state == .busy(job: "build")
    }
    #expect(await status()?.job?.runNumber == 1)
    engine.latest?.emit("2026-12-05 10:03:00Z: Job build completed with result: Succeeded")
    await until {
        await fleet.refresh(site.serviceLabel)
        return history.entries(for: site.serviceLabel).contains { $0.kind == .jobSucceeded }
    }
    #expect(history.entries(for: site.serviceLabel).first { $0.kind == .jobSucceeded }?.text == "build succeeded")
    #expect(FileManager.default.fileExists(atPath: paths.containerLog(site).path))

    #expect(try await fleet.remove(site.serviceLabel, deleteFolder: false) == .deregistered)
    #expect(engine.all.isEmpty && engine.images.isEmpty)
}

@Test(.timeLimit(.minutes(1))) func detailsShowGitHubsAnswerFromAfterTheContainerConnected() async throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-fleet-iso-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    let paths = HelmrPaths(home: home)
    let site = RunnerConfig(owner: "acme", repo: "site", runnerName: "Mac-site", labels: ["site"],
                            kind: .isolated(IsolatedSettings(engine: .dockerDesktop)))
    let siteHub = FakeGitHub()
    siteHub.runnerResult = .success(nil)
    let engine = FakeContainerEngine(kind: .dockerDesktop)
    let fleet = Fleet(FleetEnvironment(
        paths: paths, service: FakeService(), registrar: FakeRegistrar(), history: HistoryStore(fileURL: paths.historyFile),
        makeGitHub: { _ in siteHub }, watchEvents: true, // the console's lines lead to a check
        makeEngine: { _ in engine }, containerfile: "FROM ubuntu:24.04\n"))
    await fleet.add(site, paused: false, watchQueue: false)
    func status() async -> RunnerStatus? { await fleet.statuses().first { $0.config == site } }
    await until {
        await fleet.refresh(site.serviceLabel)
        return await status()?.details.isolated?.containerID != nil
    }
    // GitHub listed the new registration offline; now the container connects and GitHub says online.
    guard case .success(let listed?) = siteHub.runnerResult else { Issue.record("not registered"); return }
    #expect(await status()?.details.remote == .runner(listed))
    let online = RemoteRunner(id: listed.id, name: listed.name, isOnline: true, busy: false)
    siteHub.runnerResult = .success(online)
    engine.latest?.emit("2026-12-05 10:00:00Z: Listening for Jobs")
    // No refresh asked here: the console's change alone leads to a fresh answer.
    await until { await status()?.details.remote == .runner(online) }
    #expect(await status()?.details.remote == .runner(online))
    #expect(await status()?.state == .online)
    _ = try await fleet.remove(site.serviceLabel, deleteFolder: false)
}

@Test(.timeLimit(.minutes(1))) func quittingDetachesEveryIsolatedRunnersContainer() async throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-fleet-iso-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    let paths = HelmrPaths(home: home)
    let site = RunnerConfig(owner: "acme", repo: "site", runnerName: "Mac-site", labels: ["site"],
                            kind: .isolated(IsolatedSettings(engine: .dockerDesktop)))
    let widget = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])
    let hub = FakeGitHub()
    hub.runnerResult = .success(nil)
    let engine = FakeContainerEngine(kind: .dockerDesktop)
    let fleet = Fleet(FleetEnvironment(
        paths: paths, service: FakeService(), registrar: FakeRegistrar(), history: HistoryStore(fileURL: paths.historyFile),
        makeGitHub: { $0.slug == site.slug ? hub : FakeGitHub() }, watchEvents: false,
        makeEngine: { _ in engine }, containerfile: "FROM ubuntu:24.04\n"))
    await fleet.add(widget, paused: false, watchQueue: false)
    await fleet.add(site, paused: false, watchQueue: false)
    await until {
        await fleet.refresh(site.serviceLabel)
        return engine.live.count == 1
    }
    let attachment = try #require(engine.latest)

    fleet.detachContainers() // synchronous, for applicationWillTerminate
    #expect(attachment.detached)
    #expect(engine.live.count == 1) // the container keeps running
    #expect(!engine.calls.contains { $0.hasPrefix("stop ") || $0.hasPrefix("delete ") })
}

/// An isolated runner whose repository also has a host runner (added by Helmr 0.7.0) is not
/// supervised. Cleaning it up does what removing it does, and leaves the host runner alone.
private struct ShadowRig {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-fleet-shadow-\(UUID().uuidString)")
    let paths: HelmrPaths
    let boxed = RunnerConfig(owner: "acme", repo: "boxed", runnerName: "Mac-boxed", labels: ["boxed"],
                             kind: .isolated(IsolatedSettings(engine: .dockerDesktop)))
    let host = RunnerConfig(owner: "acme", repo: "boxed", runnerName: "Mac-boxed", labels: ["boxed"])
    let hub = FakeGitHub()
    let engine = FakeContainerEngine(kind: .dockerDesktop)
    let service = FakeService()
    let fleet: Fleet

    init() {
        paths = HelmrPaths(home: home)
        fleet = Fleet(FleetEnvironment(
            paths: paths, service: service, registrar: FakeRegistrar(), history: HistoryStore(fileURL: paths.historyFile),
            makeGitHub: { [hub] _ in hub }, watchEvents: false,
            makeEngine: { [engine] _ in engine }, containerfile: "FROM ubuntu:24.04\n"))
        // A container left waiting, registered as id 31, which Helmr issued.
        engine.adopt(ContainerInfo(id: "helmr-acme-boxed-left", labels: [ContainerLabels.runner: boxed.serviceLabel,
                                                                         ContainerLabels.runnerID: "31"],
                                   state: .running))
        hub.runnerResult = .success(RemoteRunner(id: 31, name: "Mac-boxed", isOnline: true, busy: false))
        let issued = paths.issuedRunnerIDs(boxed)
        try? FileManager.default.createDirectory(at: issued.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode([30, 31]).write(to: issued)
    }

    func discard() { try? FileManager.default.removeItem(at: home) }
}

@Test(.timeLimit(.minutes(1))) func cleaningUpAnUnsupervisedIsolatedRunnerRemovesItsContainersAndRegistration() async throws {
    let rig = ShadowRig()
    defer { rig.discard() }
    let marker = rig.paths.runnerRoot(rig.host).appendingPathComponent("config.sh")
    try Data("host".utf8).write(to: marker)
    await rig.fleet.add(rig.host, paused: false, watchQueue: false)

    #expect(await rig.fleet.cleanUpUnsupervised(rig.boxed))
    #expect(rig.engine.all.isEmpty) // stopped and deleted
    #expect(rig.hub.deleted == [31])
    #expect(FileManager.default.fileExists(atPath: marker.path)) // the host runner's folder stays
    #expect(await rig.fleet.statuses().map(\.config) == [rig.host]) // and so does its supervision
    #expect(rig.service.calls.isEmpty)
}

@Test(.timeLimit(.minutes(1))) func anUnsupervisedIsolatedRunnerIsKeptWhenItsCleanupFails() async throws {
    // The engine cannot list containers.
    let unlisted = ShadowRig()
    defer { unlisted.discard() }
    unlisted.engine.listError = .command("no engine")
    #expect(await !unlisted.fleet.cleanUpUnsupervised(unlisted.boxed))

    // A container that will not stop is still there afterwards.
    let stuck = ShadowRig()
    defer { stuck.discard() }
    stuck.engine.stopError = .command("busy")
    #expect(await !stuck.fleet.cleanUpUnsupervised(stuck.boxed))
    #expect(stuck.engine.all.count == 1)

    // GitHub could not be told.
    let offline = ShadowRig()
    defer { offline.discard() }
    offline.hub.runnerAnswers = [.success(nil)] // asked whether it is busy: not listed
    offline.hub.runnerResult = .failure(.transport("offline"))
    #expect(await !offline.fleet.cleanUpUnsupervised(offline.boxed))
    #expect(offline.engine.all.isEmpty) // the container went; the next try asks GitHub again
    offline.hub.runnerResult = .success(RemoteRunner(id: 31, name: "Mac-boxed", isOnline: false, busy: false))
    #expect(await offline.fleet.cleanUpUnsupervised(offline.boxed))
    #expect(offline.hub.deleted == [31]) // id 31 was remembered from the container's label
}

@Test(.timeLimit(.minutes(1))) func anIsolatedRunnerTheFleetSupervisesIsNotCleanedUpBehindItsBack() async throws {
    let rig = ShadowRig()
    defer { rig.discard() }
    rig.engine.adopt(ContainerInfo(id: "other", labels: [:], state: .running))
    await rig.fleet.add(rig.boxed, paused: true, watchQueue: false)
    #expect(await !rig.fleet.cleanUpUnsupervised(rig.boxed))
    #expect(rig.engine.all.count == 2)
    #expect(rig.hub.deleted.isEmpty)
}

@Test(.timeLimit(.minutes(1))) func anUnsupervisedIsolatedRunnerBusyWithAJobIsLeftForTheNextLaunch() async throws {
    let rig = ShadowRig()
    defer { rig.discard() }
    rig.hub.runnerResult = .success(RemoteRunner(id: 31, name: "Mac-boxed", isOnline: true, busy: true))
    #expect(await !rig.fleet.cleanUpUnsupervised(rig.boxed))
    #expect(!rig.engine.calls.contains { $0.hasPrefix("stop ") || $0.hasPrefix("delete ") })
    #expect(rig.engine.live.count == 1) // the job goes on
    #expect(rig.hub.deleted.isEmpty)

    // GitHub cannot say whether it is busy: nothing is stopped either.
    rig.hub.runnerResult = .failure(.transport("offline"))
    #expect(await !rig.fleet.cleanUpUnsupervised(rig.boxed))
    #expect(rig.engine.live.count == 1)

    // The job is done: the next try cleans up as before.
    rig.hub.runnerResult = .success(RemoteRunner(id: 31, name: "Mac-boxed", isOnline: true, busy: false))
    #expect(await rig.fleet.cleanUpUnsupervised(rig.boxed))
    #expect(rig.engine.all.isEmpty)
    #expect(rig.hub.deleted == [31])
}
