import Foundation
import Testing
@testable import HelmrCore

private let listening = "[x INFO Terminal] WRITE LINE: 2026-11-29 00:30:01Z: Listening for Jobs\n"
private let started = "[x INFO Terminal] WRITE LINE: 2026-11-29 00:32:35Z: Running job: build and test\n"
private let completed = "[x INFO Terminal] WRITE LINE: 2026-11-29 00:33:34Z: Job build and test completed with result: Succeeded\n"
private let link = JobLink(name: "build and test", url: URL(string: "https://github.com/acme/widget/actions/runs/5/job/2")!,
                           runNumber: 412, branch: "main")

private final class FleetRig: @unchecked Sendable {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-fleet-\(UUID().uuidString)")
    let paths: HelmrPaths
    let service = FakeService()
    let registrar = FakeRegistrar()
    let clock = TestClock()
    let history: HistoryStore
    let widget = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])
    let gadget = RunnerConfig(owner: "acme", repo: "gadget", runnerName: "Mac-gadget", labels: ["gadget"])
    let widgetHub = FakeGitHub()
    let gadgetHub = FakeGitHub()

    init() {
        paths = HelmrPaths(home: home)
        history = HistoryStore(fileURL: paths.historyFile)
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    func fleet(watchEvents: Bool = false) -> Fleet {
        let hubs = [widget.slug: widgetHub, gadget.slug: gadgetHub]
        return Fleet(FleetEnvironment(
            paths: paths, service: service, registrar: registrar, history: history,
            makeGitHub: { hubs[$0.slug]! }, now: { [clock] in clock.date }, watchEvents: watchEvents))
    }

    func appendLog(_ text: String, for config: RunnerConfig) throws {
        let dir = paths.diagDir(config)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("Runner_20261129-003000-utc.log")
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }
}

/// The pid of a process that has already exited and been reaped.
private func exitedPid() throws -> Int {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try process.run()
    process.waitUntilExit()
    return Int(process.processIdentifier)
}

@Test func reportsAStatusPerRunnerInTheOrderAdded() async {
    let rig = FleetRig()
    rig.gadgetHub.runnerResult = .success(RemoteRunner(id: 4, name: "Mac-gadget", isOnline: true, busy: true))
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    await fleet.add(rig.gadget, paused: false, watchQueue: false)
    await fleet.add(rig.widget, paused: false, watchQueue: false) // adding twice changes nothing
    await fleet.refreshAll()

    let statuses = await fleet.statuses()
    #expect(statuses.map(\.config) == [rig.widget, rig.gadget])
    #expect(statuses.map(\.state) == [.online, .busy(job: nil)])
}

@Test func aJobGetsItsLinkAndLandsInHistory() async throws {
    let rig = FleetRig()
    rig.widgetHub.currentJobResult = link
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    try rig.appendLog(listening, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel) // attaches to the log quietly

    try rig.appendLog(started, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel)
    #expect(await fleet.statuses().first?.job == link)
    #expect(rig.widgetHub.currentJobCalls == 1)

    rig.clock.advance(59)
    try rig.appendLog(completed, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel)
    #expect(await fleet.statuses().first?.job == nil)
    #expect(rig.history.entries(for: rig.widget.serviceLabel) == [
        HistoryEntry(date: rig.clock.date, kind: .jobSucceeded, text: "build and test succeeded", url: link.url),
    ])
}

@Test func aFailedJobIsRecordedAsFailed() async throws {
    let rig = FleetRig()
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    try rig.appendLog(listening, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel)
    try rig.appendLog(started + completed.replacingOccurrences(of: "Succeeded", with: "Failed"), for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel)
    let entry = try #require(rig.history.entries(for: rig.widget.serviceLabel).first)
    #expect(entry.kind == .jobFailed)
    #expect(entry.text == "build and test failed")
}

@Test func aRepairIsRecordedAndAnnouncedToSubscribers() async {
    let rig = FleetRig()
    rig.widgetHub.runnerResult = .success(nil) // GitHub dropped the registration
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    let updates = await fleet.updates()

    await fleet.refresh(rig.widget.serviceLabel)

    var iterator = updates.makeAsyncIterator()
    let update = await iterator.next()
    #expect(update?.events == [RunnerEvent(config: rig.widget, event: .reRegistered(lostAt: rig.clock.date, at: rig.clock.date))])
    #expect(update?.statuses.first?.state == .connecting)
    #expect(rig.registrar.configureCalls == 1)
    let entry = rig.history.entries(for: rig.widget.serviceLabel).first
    #expect(entry?.kind == .repaired)
    #expect(entry?.text == "Re-registered by Helmr")
}

@Test func aRequestedReRegistrationIsRecordedAndAnnounced() async {
    let rig = FleetRig()
    rig.widgetHub.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false))
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    let updates = await fleet.updates()

    await fleet.reRegister(rig.widget.serviceLabel)

    var iterator = updates.makeAsyncIterator()
    let update = await iterator.next()
    #expect(update?.events == [RunnerEvent(config: rig.widget, event: .reRegistered(lostAt: rig.clock.date, at: rig.clock.date))])
    #expect(update?.statuses.first?.state == .connecting)
    #expect(rig.registrar.configureCalls == 1)
    #expect(rig.history.entries(for: rig.widget.serviceLabel).first?.text == "Re-registered by Helmr")
}

@Test func theIntervalIsShortOnlyWhenSomethingIsWrong() {
    #expect(Fleet.interval(for: []) == 300)
    #expect(Fleet.interval(for: [.online, .busy(job: nil), .stopped]) == 300)
    #expect(Fleet.interval(for: [.online, .registrationLost]) == 60)
    #expect(Fleet.interval(for: [.connecting]) == 60)
    #expect(Fleet.interval(for: [.unknown("x"), .online]) == 60)
}

@Test func pauseResumeAndRemove() async throws {
    let rig = FleetRig()
    let fleet = rig.fleet()
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    await fleet.add(rig.gadget, paused: false, watchQueue: false)
    await fleet.refreshAll()

    try await fleet.pause(rig.widget.serviceLabel)
    #expect(await fleet.statuses().first?.state == .stopped)
    try await fleet.resume(rig.widget.serviceLabel)
    #expect(await fleet.statuses().first?.state != .stopped)

    rig.history.append(HistoryEntry(date: rig.clock.date, kind: .repaired, text: "x"), for: rig.widget.serviceLabel)
    #expect(try await fleet.remove(rig.widget.serviceLabel, deleteFolder: false) == true)
    #expect(await fleet.statuses().map(\.config) == [rig.gadget])
    #expect(rig.widgetHub.deleted == [9])
    #expect(rig.history.entries(for: rig.widget.serviceLabel).isEmpty)
}

@Test func anUnknownLabelIsIgnored() async throws {
    let fleet = FleetRig().fleet()
    await fleet.refresh("nope")
    try await fleet.pause("nope")
    #expect(try await fleet.remove("nope", deleteFolder: true) == false)
    #expect(await fleet.statuses().isEmpty)
}

/// Real file events: appending a job line to the log refreshes the runner by itself.
@Test func aLogChangeRefreshesTheRunnerByItself() async throws {
    let rig = FleetRig()
    rig.widgetHub.currentJobResult = link
    // A live pid, so a process exit cannot be what refreshes the runner here.
    rig.service.current = ServiceStatus(loaded: true, pid: Int(ProcessInfo.processInfo.processIdentifier))
    let fleet = rig.fleet(watchEvents: true)
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    try rig.appendLog(listening, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel) // attaches and arms the watchers

    try rig.appendLog(started, for: rig.widget)
    var seen = false
    for _ in 0..<80 where !seen {
        try await Task.sleep(for: .milliseconds(50))
        seen = await fleet.statuses().first?.job == link
    }
    #expect(seen)
}

/// A service pid that names no live process makes the exit watcher fire at once. The fleet
/// refreshes for that exit once and does not re-arm the watcher for the same pid again.
@Test func aDeadServicePidDoesNotCauseARefreshStorm() async throws {
    let rig = FleetRig()
    rig.service.current = ServiceStatus(loaded: true, pid: try exitedPid())
    let fleet = rig.fleet(watchEvents: true)
    await fleet.add(rig.widget, paused: false, watchQueue: false)
    try rig.appendLog(listening, for: rig.widget)
    await fleet.refresh(rig.widget.serviceLabel) // arms the watchers; the exit fires at once

    try await Task.sleep(for: .seconds(1))
    let settled = rig.service.repairChecks
    try await Task.sleep(for: .seconds(1))
    #expect(settled == 2) // the refresh by hand, then one for the exit
    #expect(rig.service.repairChecks == settled)
}
