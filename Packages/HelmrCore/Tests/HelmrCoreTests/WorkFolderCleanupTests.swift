import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

private final class Box: @unchecked Sendable {
    var size: Int64 = 0
    var limit: Int64? = 10_000_000_000
    var measured = 0
}

private struct Rig {
    let github = FakeGitHub()
    let service = FakeService()
    let registrar = FakeRegistrar()
    let clock = TestClock()
    let box = Box()
    let home: URL
    let paths: HelmrPaths
    let config = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])

    init() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-work-\(UUID().uuidString)")
        paths = HelmrPaths(home: home)
        try FileManager.default.createDirectory(at: paths.workDir(config), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: paths.workDir(config).appendingPathComponent("file"))
    }

    func supervisor(userStopped: Bool = false) -> Supervisor {
        Supervisor(config: config, paths: paths, github: github, service: service, registrar: registrar,
                   userStopped: userStopped, watchQueue: false,
                   readLog: { _ in .empty },
                   workFolderLimit: { [box] in box.limit },
                   measureWork: { [box] _ in box.measured += 1; return box.size },
                   now: { [clock] in clock.date })
    }

    var work: URL { paths.workDir(config) }

    /// Waits up to two seconds for the detached deletion to finish.
    func movedFoldersGone() async -> Bool {
        let parent = work.deletingLastPathComponent()
        for _ in 0..<40 {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
            if !names.contains(where: { $0.hasPrefix("_work.cleaning-") }) { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return false
    }
}

@Test func cleansAnIdleRunnerOverTheLimit() async throws {
    let rig = try Rig()
    defer { try? FileManager.default.removeItem(at: rig.home) }
    rig.box.size = 12_000_000_000
    let snapshot = await rig.supervisor().tick()
    #expect(snapshot.events.contains(.workFolderCleaned(bytes: 12_000_000_000)))
    #expect(rig.service.calls == ["unload", "load"])
    #expect(!FileManager.default.fileExists(atPath: rig.work.path))
    #expect(await rig.movedFoldersGone())
}

@Test func leavesAFolderUnderTheLimit() async throws {
    let rig = try Rig()
    defer { try? FileManager.default.removeItem(at: rig.home) }
    rig.box.size = 9_000_000_000
    let snapshot = await rig.supervisor().tick()
    #expect(snapshot.events.isEmpty)
    #expect(!rig.service.calls.contains("unload"))
    #expect(FileManager.default.fileExists(atPath: rig.work.path))
}

@Test func measuresAtMostEverySixHours() async throws {
    let rig = try Rig()
    defer { try? FileManager.default.removeItem(at: rig.home) }
    let supervisor = rig.supervisor()
    _ = await supervisor.tick()
    rig.clock.advance(60)
    _ = await supervisor.tick()
    #expect(rig.box.measured == 1)
    rig.clock.advance(21_600)
    _ = await supervisor.tick()
    #expect(rig.box.measured == 2)
}

@Test func neverCleansDuringAJob() async throws {
    let rig = try Rig()
    defer { try? FileManager.default.removeItem(at: rig.home) }
    rig.box.size = 12_000_000_000
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: true))
    let supervisor = rig.supervisor()
    let busy = await supervisor.tick()
    #expect(busy.state.isBusy)
    #expect(rig.box.measured == 0)
    #expect(!rig.service.calls.contains("unload"))

    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    rig.clock.advance(5)
    let idle = await supervisor.tick(forceRemote: true)
    #expect(idle.events.contains(.workFolderCleaned(bytes: 12_000_000_000)))
}

@Test func neverCleansAPausedRunner() async throws {
    let rig = try Rig()
    defer { try? FileManager.default.removeItem(at: rig.home) }
    rig.box.size = 12_000_000_000
    _ = await rig.supervisor(userStopped: true).tick()
    #expect(rig.box.measured == 0)
    #expect(!rig.service.calls.contains("unload"))
    #expect(!rig.service.calls.contains("load"))
}

@Test func offNeverMeasures() async throws {
    let rig = try Rig()
    defer { try? FileManager.default.removeItem(at: rig.home) }
    rig.box.limit = nil
    rig.box.size = 12_000_000_000
    let supervisor = rig.supervisor()
    for _ in 0..<3 {
        _ = await supervisor.tick()
        rig.clock.advance(21_600)
    }
    #expect(rig.box.measured == 0)
    #expect(rig.service.calls.isEmpty)
}

@Test func loadsAgainWhenTheMoveFails() async throws {
    let rig = try Rig()
    let root = rig.paths.runnerRoot(rig.config)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        try? FileManager.default.removeItem(at: rig.home)
    }
    rig.box.size = 12_000_000_000
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
    let snapshot = await rig.supervisor().tick()
    #expect(rig.service.calls == ["unload", "load"])
    #expect(!snapshot.events.contains { if case .workFolderCleaned = $0 { true } else { false } })
    #expect(FileManager.default.fileExists(atPath: rig.work.path))
}

@Test func deletesLeftoversAtTheNextCheck() async throws {
    let rig = try Rig()
    defer { try? FileManager.default.removeItem(at: rig.home) }
    let leftover = rig.work.deletingLastPathComponent().appendingPathComponent("_work.cleaning-old")
    try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
    rig.box.size = 1_000_000_000
    _ = await rig.supervisor().tick()
    #expect(!FileManager.default.fileExists(atPath: leftover.path))
    #expect(FileManager.default.fileExists(atPath: rig.work.path))
}

@Test func neverCleansWhileTheLogShowsAJob() async throws {
    let rig = try Rig()
    defer { try? FileManager.default.removeItem(at: rig.home) }
    rig.box.size = 12_000_000_000
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    let supervisor = Supervisor(config: rig.config, paths: rig.paths, github: rig.github, service: rig.service,
                                registrar: rig.registrar, userStopped: false, watchQueue: false,
                                readLog: { _ in LogSnapshot(currentJob: "build") },
                                workFolderLimit: { [box = rig.box] in box.limit },
                                measureWork: { [box = rig.box] _ in box.measured += 1; return box.size },
                                now: { [clock = rig.clock] in clock.date })
    _ = await supervisor.tick()
    #expect(rig.box.measured == 0)
    #expect(!rig.service.calls.contains("unload"))
}

private final class LogCalls: @unchecked Sendable { var count = 0 }

@Test func doesNotStopTheRunnerWhenAJobStartsAfterTheMeasure() async throws {
    let rig = try Rig()
    defer { try? FileManager.default.removeItem(at: rig.home) }
    rig.box.size = 12_000_000_000
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    let calls = LogCalls()
    let supervisor = Supervisor(config: rig.config, paths: rig.paths, github: rig.github, service: rig.service,
                                registrar: rig.registrar, userStopped: false, watchQueue: false,
                                readLog: { _ in
                                    calls.count += 1
                                    return calls.count == 1 ? .empty : LogSnapshot(currentJob: "build")
                                },
                                workFolderLimit: { [box = rig.box] in box.limit },
                                measureWork: { [box = rig.box] _ in box.measured += 1; return box.size },
                                now: { [clock = rig.clock] in clock.date })
    let snapshot = await supervisor.tick()
    #expect(rig.box.measured == 1)
    #expect(!rig.service.calls.contains("unload"))
    #expect(!snapshot.events.contains(.workFolderCleaned(bytes: 12_000_000_000)))
    #expect(FileManager.default.fileExists(atPath: rig.work.path))
}

@Test func retriesTheLoadWhenItFailsAfterACleanup() async throws {
    let rig = try Rig()
    defer { try? FileManager.default.removeItem(at: rig.home) }
    rig.box.size = 12_000_000_000
    rig.service.loadError = ServiceError.launchctl("Bootstrap failed: 5: Input/output error")
    let supervisor = rig.supervisor()
    _ = await supervisor.tick()
    #expect(rig.service.calls == ["unload", "load"])
    rig.service.loadError = nil
    rig.clock.advance(5)
    _ = await supervisor.tick()
    #expect(rig.service.calls.filter { $0 == "load" }.count == 2)
    #expect(rig.service.current.loaded)
}
