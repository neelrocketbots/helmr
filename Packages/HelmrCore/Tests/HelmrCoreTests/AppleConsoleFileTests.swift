import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

// An isolated runner on Apple's container, driven through the real `AppleContainerEngine` with its
// CLI played by fakes: the follow of a container is an `exec` that reads the console file inside it.

/// Waits, up to about two seconds, until `condition` holds. false if it never did.
private func until(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<2000 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return false
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}

private let tailArguments = ["tail", "-n", "+1", "-F", RunnerImage.consoleFile]

/// The containers `container` has, as its `list` and `inspect` print them.
private final class AppleRig: @unchecked Sendable {
    let config = RunnerConfig(owner: "acme", repo: "Site", runnerName: "Mac-site", labels: ["site"],
                              kind: .isolated(IsolatedSettings(engine: .appleContainer, cpus: 2, memoryGB: 4)))
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-apple-\(UUID().uuidString)")
    let github = FakeGitHub()
    let commands = FakeCommands()
    let launcher = FakeLauncher()
    let feed = ConsoleFeed()
    let clock = Clock()
    private let lock = NSLock()
    private var containers: [String: (labels: [String: String], running: Bool)] = [:]
    private var order: [String] = []
    /// The next checks for the console file that the engine fails, as a busy apiserver would.
    var failingChecks = 0
    /// When set, what a follow prints at once, as container 1.7.1 does after a relaunch: `logs` has
    /// only what came before the old Helmr quit, the console file has everything.
    var printed: (logs: [String], file: [String])?

    init() {
        github.runnerResult = .success(nil)
        commands.respond = { [weak self] call in self?.answer(call.arguments) ?? CommandResult(exitCode: 1, stderr: "gone") }
        launcher.play = { [weak self] attachment in
            guard let self, let printed, let launch = launcher.launches.last else { return }
            let lines = launch.arguments.first == "logs" ? printed.logs : launch.arguments.first == "exec" ? printed.file : []
            for line in lines { attachment.emit(line) }
        }
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    var engine: AppleContainerEngine { AppleContainerEngine(commands: commands, launcher: launcher, fileExists: { _ in true }) }

    func add(_ id: String, runnerID: Int) {
        lock.withLock {
            containers[id] = ([ContainerLabels.runner: config.serviceLabel, ContainerLabels.runnerID: String(runnerID)], true)
            order.append(id)
        }
    }

    /// The container's process ends; the CLI attached to it ends with it, as an `exec` does.
    func exit(_ id: String, attachment: FakeAttachment) {
        lock.withLock { containers[id]?.running = false }
        attachment.end(137)
    }

    func supervisor() -> IsolatedSupervisor {
        let clock = clock
        return IsolatedSupervisor(
            config: config, paths: HelmrPaths(home: home), github: github, engine: engine,
            images: ImageBuilds(contextRoot: home.appendingPathComponent("_image")), containerfile: "FROM ubuntu:24.04\n",
            feed: feed, userStopped: false, watchQueue: false, pause: { _ in await Task.yield() },
            timeout: { try? await Task.sleep(for: .seconds($0)) }, now: { clock.now }, makeSuffix: { "1a2b3c4d" })
    }

    var commandLines: [[String]] { commands.calls.map(\.arguments) }

    private func json(_ ids: [String]) -> String {
        let items = ids.compactMap { id -> String? in
            guard let container = containers[id] else { return nil }
            let labels = container.labels.sorted { $0.key < $1.key }.map { "\"\($0.key)\":\"\($0.value)\"" }.joined(separator: ",")
            return #"{"configuration":{"id":"\#(id)","labels":{\#(labels)}},"status":"\#(container.running ? "running" : "stopped")"}"#
        }
        return "[" + items.joined(separator: ",") + "]"
    }

    private func answer(_ arguments: [String]) -> CommandResult {
        lock.withLock {
            switch arguments.first {
            case "system": return CommandResult(exitCode: 0, stdout: "apiserver is running\n")
            case "image" where arguments.dropFirst().first == "list": return CommandResult(exitCode: 0, stdout: "[]")
            case "list": return CommandResult(exitCode: 0, stdout: json(order))
            case "inspect":
                guard containers[arguments[1]] != nil else { return CommandResult(exitCode: 1, stderr: "Error: container not found") }
                return CommandResult(exitCode: 0, stdout: json([arguments[1]]))
            case "exec":
                if failingChecks > 0 {
                    failingChecks -= 1
                    return CommandResult(exitCode: 1, stderr: "Error: XPC connection interrupted\n")
                }
                guard let container = containers[arguments[1]] else {
                    return CommandResult(exitCode: 1, stderr: "Error: get failed: container \(arguments[1]) not found\n")
                }
                return container.running ? CommandResult(exitCode: 0)
                    : CommandResult(exitCode: 1, stderr: "Error: container \(arguments[1]) is not running\n")
            case "stop":
                containers[arguments[1]]?.running = false
                return CommandResult(exitCode: 0)
            case "delete":
                containers[arguments[1]] = nil
                order.removeAll { $0 == arguments[1] }
                return CommandResult(exitCode: 0)
            default: return CommandResult(exitCode: 0)
            }
        }
    }
}

/// After a relaunch, `container logs` of the busy container stops at the moment the old Helmr quit.
/// The console file has every line: those from while Helmr was closed, then the new ones.
@Test(.timeLimit(.minutes(1))) func anAdoptedAppleContainerIsReadFromItsConsoleFile() async throws {
    let rig = AppleRig()
    rig.add("busy", runnerID: 7)
    rig.github.runnerResult = .success(RemoteRunner(id: 7, name: "Mac-site", isOnline: true, busy: true))
    let supervisor = rig.supervisor()
    #expect(await until { await supervisor.tick().details.isolated?.containerID == "busy" })
    #expect(rig.commandLines.contains(["exec", "busy", "test", "-f", RunnerImage.consoleFile]))
    #expect(rig.launcher.launches.map(\.arguments) == [["exec", "busy"] + tailArguments])
    let follow = try #require(rig.launcher.attachments.last)

    // The file from its start: the job began while Helmr was closed, after `logs` stopped.
    for line in ["√ Connected to GitHub", "", "Current runner version: '2.338.2'",
                 "2026-12-06 02:28:40Z: Listening for Jobs", "2026-12-06 02:31:00Z: Running job: build"] {
        follow.emit(line)
    }
    #expect(await until { await supervisor.tick().state == .busy(job: "build") })
    follow.emit("2026-12-06 02:35:00Z: Job build completed with result: Succeeded") // printed after the relaunch
    #expect(await until { rig.feed.snapshot.currentJob == nil })
    #expect(rig.feed.poll().events == [.listening, .jobStarted("build"), .jobCompleted("build", result: "Succeeded")])

    // The container exits and the `exec` ends with it; the engine confirms the end.
    rig.github.runnerResult = .success(nil)
    rig.exit("busy", attachment: follow)
    #expect(await until {
        _ = await supervisor.tick()
        return rig.commandLines.contains(["delete", "busy"])
    })
    #expect(rig.github.deleted.contains(7))
    #expect(await until {
        _ = await supervisor.tick()
        return rig.launcher.launches.last?.arguments.first == "run"
    })
    #expect(rig.launcher.launches.filter { $0.arguments.first == "exec" }.count == 1) // never followed again
}

/// A check for the console file that the engine fails is not taken for an older image: the busy
/// container is followed through its file at a later check, never through `logs`.
@Test(.timeLimit(.minutes(1))) func aFailedCheckForTheConsoleFileIsTriedAgainNotReadThroughLogs() async throws {
    let rig = AppleRig()
    rig.add("busy", runnerID: 7)
    rig.github.runnerResult = .success(RemoteRunner(id: 7, name: "Mac-site", isOnline: true, busy: true))
    rig.failingChecks = 1
    let supervisor = rig.supervisor()
    #expect(await until { await supervisor.tick().details.isolated?.containerID == "busy" })
    #expect(rig.commandLines.filter { $0.first == "exec" }.count == 2) // the failed check, then the one that found the file
    #expect(rig.launcher.launches.map(\.arguments) == [["exec", "busy"] + tailArguments])
    #expect(rig.github.jitCalls.isEmpty) // no second container beside the busy one meanwhile
}

/// The job began while Helmr was closed, so only the console file names it. Its time limit counts
/// from the adoption, whatever the file says: the job may have begun any time before, and a line
/// read now says nothing about when.
@Test(.timeLimit(.minutes(1))) func anAdoptedAppleContainersJobFromTheFileStillHasGitHubsLimit() async throws {
    let rig = AppleRig()
    rig.add("busy", runnerID: 7)
    rig.github.runnerResult = .success(RemoteRunner(id: 7, name: "Mac-site", isOnline: true, busy: true))
    rig.printed = (logs: ["2026-12-06 02:28:40Z: Listening for Jobs"],
                   file: ["2026-12-06 02:28:40Z: Listening for Jobs", "2026-12-06 02:31:00Z: Running job: build"])
    let supervisor = rig.supervisor()
    #expect(await until { await supervisor.tick().details.isolated?.containerID == "busy" })
    let follow = try #require(rig.launcher.attachments.last)
    #expect(await until { await supervisor.tick().state == .busy(job: "build") })

    rig.clock.advance(IsolatedSupervisor.jobLimit - 1)
    _ = await supervisor.tick()
    #expect(!rig.commandLines.contains(["stop", "busy"]))
    rig.clock.advance(2)
    let stopping = Task { await supervisor.tick() }
    #expect(await until { rig.commandLines.contains(["stop", "busy"]) })
    follow.end(137) // the `exec` ends as the container stops
    _ = await stopping.value
    #expect(await until {
        _ = await supervisor.tick()
        return rig.commandLines.contains(["delete", "busy"])
    })
}

/// The `run` that started a container ends while the container runs: it is followed through its
/// console file, which lacks the run's blank first line and the dying CLI's own error, and each
/// line is still read once.
@Test(.timeLimit(.minutes(1))) func aContainerFollowedAgainThroughItsConsoleFileIsReadOnce() async throws {
    let rig = AppleRig()
    let supervisor = rig.supervisor()
    let id = "helmr-acme-site-1a2b3c4d"
    #expect(await until { await supervisor.tick().details.isolated?.containerID == id })
    rig.add(id, runnerID: 101)
    let run = try #require(rig.launcher.attachments.last)
    #expect(rig.launcher.launches.last?.arguments.first == "run")
    let before = ["", "√ Connected to GitHub", "", "2026-12-06 02:28:40Z: Listening for Jobs",
                  "2026-12-06 02:31:00Z: Running job: build"]
    for line in before { run.emit(line) }
    #expect(await until { rig.feed.snapshot.currentJob == "build" })
    _ = rig.feed.poll()
    run.fail(1, saying: "Error: unexpected EOF")
    #expect(await until {
        _ = await supervisor.tick()
        return rig.launcher.launches.last?.arguments == ["exec", id] + tailArguments
    })
    let follow = try #require(rig.launcher.attachments.last)
    for line in before.dropFirst() { follow.emit(line) }
    follow.emit("2026-12-06 02:35:00Z: Job build completed with result: Succeeded")
    #expect(await until { rig.feed.snapshot.currentJob == nil })
    #expect(rig.feed.poll().events == [.jobCompleted("build", result: "Succeeded")])

    rig.github.runnerResult = .success(nil)
    rig.exit(id, attachment: follow)
    #expect(await until {
        _ = await supervisor.tick()
        return rig.commandLines.contains(["delete", id])
    })
}

/// The same, through the fleet: what the adopted container's console file says reaches the history.
@Test(.timeLimit(.minutes(1))) func anAdoptedAppleContainersJobReachesTheHistory() async throws {
    let rig = AppleRig()
    rig.add("busy", runnerID: 7)
    rig.github.runnerResult = .success(RemoteRunner(id: 7, name: "Mac-site", isOnline: true, busy: true))
    let paths = HelmrPaths(home: rig.home)
    let history = HistoryStore(fileURL: paths.historyFile)
    let engine = rig.engine
    let fleet = Fleet(FleetEnvironment(
        paths: paths, service: FakeService(), registrar: FakeRegistrar(), history: history,
        makeGitHub: { [github = rig.github] _ in github }, watchEvents: false,
        makeEngine: { _ in engine }, containerfile: "FROM ubuntu:24.04\n"))
    await fleet.add(rig.config, paused: false, watchQueue: false)
    defer { fleet.detachContainers() }
    func status() async -> RunnerStatus? { await fleet.statuses().first { $0.config == rig.config } }
    #expect(await until {
        await fleet.refresh(rig.config.serviceLabel)
        return await status()?.details.isolated?.containerID == "busy"
    })
    let follow = try #require(rig.launcher.attachments.last)
    #expect(rig.launcher.launches.last?.arguments == ["exec", "busy"] + tailArguments)
    follow.emit("2026-12-06 02:28:40Z: Listening for Jobs")
    follow.emit("2026-12-06 02:31:00Z: Running job: build")
    #expect(await until {
        await fleet.refresh(rig.config.serviceLabel)
        return await status()?.state == .busy(job: "build")
    })
    follow.emit("2026-12-06 02:35:00Z: Job build completed with result: Succeeded")
    #expect(await until {
        await fleet.refresh(rig.config.serviceLabel)
        return history.entries(for: rig.config.serviceLabel).contains { $0.kind == .jobSucceeded }
    })
    #expect(history.entries(for: rig.config.serviceLabel).first { $0.kind == .jobSucceeded }?.text == "build succeeded")
}
