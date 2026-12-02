import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

private final class FactsRig: @unchecked Sendable {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-fleetfacts-\(UUID().uuidString)")
    let paths: HelmrPaths
    let service = FakeService()
    let registrar = FakeRegistrar()
    let github = FakeGitHub()
    let clock = TestClock()
    let config = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])

    init() { paths = HelmrPaths(home: home) }
    deinit { try? FileManager.default.removeItem(at: home) }

    func fleet() -> Fleet {
        Fleet(FleetEnvironment(paths: paths, service: service, registrar: registrar,
                               history: HistoryStore(fileURL: paths.historyFile),
                               makeGitHub: { [github] _ in github }, now: { [clock] in clock.date },
                               watchEvents: false))
    }
}

@Test func aStatusCarriesDetailsVersionAndProcessStart() async throws {
    let rig = FactsRig()
    let ownPid = Int(ProcessInfo.processInfo.processIdentifier)
    rig.service.current = ServiceStatus(loaded: true, pid: ownPid)
    let root = rig.paths.runnerRoot(rig.config)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    RunnerVersionReader.record("2.338.2", root: root)

    let fleet = rig.fleet()
    await fleet.add(rig.config, paused: false, watchQueue: false)
    await fleet.refresh(rig.config.serviceLabel)

    let status = try #require(await fleet.statuses().first)
    #expect(status.details.pid == ownPid)
    #expect(status.details.remoteCheckedAt == rig.clock.date)
    #expect(status.runnerVersion == "2.338.2")
    #expect(status.processStartedAt == ProcessStart.date(pid: ownPid))
    #expect(status.attention == nil)
}

/// The runner updates itself while `runsvc.sh`, the process launchd knows, keeps running.
@Test func aSelfUpdateShowsTheNewVersionThoughThePidStaysTheSame() async throws {
    let rig = FactsRig()
    rig.service.current = ServiceStatus(loaded: true, pid: Int(ProcessInfo.processInfo.processIdentifier))
    let root = rig.paths.runnerRoot(rig.config)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    RunnerVersionReader.record("2.338.2", root: root)

    let fleet = rig.fleet()
    await fleet.add(rig.config, paused: false, watchQueue: false)
    await fleet.refresh(rig.config.serviceLabel)
    #expect(await fleet.statuses().first?.runnerVersion == "2.338.2")

    try FileManager.default.createDirectory(at: root.appendingPathComponent("bin.2.340.0"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("bin").path,
                                               withDestinationPath: "bin.2.340.0")
    await fleet.refresh(rig.config.serviceLabel)
    #expect(await fleet.statuses().first?.runnerVersion == "2.340.0")
}

@Test func attentionReachesTheStatus() async throws {
    let rig = FactsRig()
    let fleet = rig.fleet()
    await fleet.add(rig.config, paused: false, watchQueue: false)
    rig.service.uninstallError = ServiceError.launchctl("Operation not permitted")
    try? await fleet.pause(rig.config.serviceLabel)
    await fleet.refresh(rig.config.serviceLabel)
    #expect(await fleet.statuses().first?.attention == .cannotStopRunner)
}

@Test func aRunnerWithNoProcessHasNoStartTime() async throws {
    let rig = FactsRig()
    rig.service.current = ServiceStatus(loaded: true, pid: nil, lastExitCode: 1)
    let fleet = rig.fleet()
    await fleet.add(rig.config, paused: false, watchQueue: false)
    await fleet.refresh(rig.config.serviceLabel)
    let status = try #require(await fleet.statuses().first)
    #expect(status.processStartedAt == nil)
    #expect(status.details.lastExitCode == 1)
}

@Test func aRunnersLastLogErrorReachesItsDetails() async throws {
    let rig = FactsRig()
    let dir = rig.paths.diagDir(rig.config)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try "[2026-11-26 14:41:54Z ERR  Terminal] WRITE ERROR: Failed to connect\n"
        .write(to: dir.appendingPathComponent("Runner_20261129-003000-utc.log"), atomically: true, encoding: .utf8)

    let fleet = rig.fleet()
    await fleet.add(rig.config, paused: false, watchQueue: false)
    await fleet.refresh(rig.config.serviceLabel)

    #expect(await fleet.statuses().first?.details.logLine == "Failed to connect")
}

@Test func aPollingListenerReachesItsDetails() async throws {
    let rig = FactsRig()
    let dir = rig.paths.diagDir(rig.config)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try "[2026-11-26 14:41:54Z INFO BrokerMessageListener] Session created.\n"
        .write(to: dir.appendingPathComponent("Runner_20261126-144100-utc.log"), atomically: true, encoding: .utf8)

    let fleet = rig.fleet()
    await fleet.add(rig.config, paused: false, watchQueue: false)
    await fleet.refresh(rig.config.serviceLabel)

    #expect(await fleet.statuses().first?.details.listenerPolling == true)
}
