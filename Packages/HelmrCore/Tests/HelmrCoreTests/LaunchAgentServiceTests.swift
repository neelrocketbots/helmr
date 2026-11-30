import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

@Test func parsesLaunchctlPrint() {
    let running = """
    gui/502/actions.runner.acme-widget.Mac-widget = {
    \tactive count = 1
    \tstate = running
    \tprogram = /Users/someone/.helmr/acme-widget/runsvc.sh
    \tpid = 4242
    \tlast exit code = (never exited)
    }
    """
    #expect(LaunchAgentService.parsePrint(running) == ServiceStatus(loaded: true, pid: 4242, lastExitCode: nil))

    let exited = "x = {\n\tstate = not running\n\tlast exit code = 3\n}\n"
    #expect(LaunchAgentService.parsePrint(exited) == ServiceStatus(loaded: true, pid: nil, lastExitCode: 3))
}

private let widget = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: [])
private let runningPrint = "x = {\n\tstate = running\n\tpid = 4242\n}\n"
private let exitedPrint = "x = {\n\tstate = not running\n\tlast exit code = 1\n}\n"

/// launchctl that reports the agent loaded, with a process only once it was kickstarted.
private func launchctl(kickstartResult: CommandResult = CommandResult(exitCode: 0)) -> FakeCommands {
    let commands = FakeCommands()
    commands.respond = { [unowned commands] call in
        switch call.arguments.first {
        case "print":
            let kickstarted = commands.calls.contains { $0.arguments.first == "kickstart" }
            return CommandResult(exitCode: 0, stdout: kickstarted && kickstartResult.exitCode == 0 ? runningPrint : exitedPrint)
        case "kickstart":
            return kickstartResult
        default:
            return CommandResult(exitCode: 0)
        }
    }
    return commands
}

/// Start Runner on an agent whose process exited: launchd keeps such a job loaded, so a load
/// alone would leave it not running.
@Test func loadingAnAgentWhoseProcessExitedStartsItAgain() async throws {
    let commands = launchctl()
    let service = LaunchAgentService(paths: HelmrPaths(home: URL(fileURLWithPath: "/h")), commands: commands, uid: 501)
    try await service.load(widget)
    #expect(commands.calls.map(\.arguments).contains(["kickstart", "gui/501/actions.runner.acme-widget.Mac-widget"]))
    #expect(!commands.calls.contains { $0.arguments.first == "bootstrap" })
    #expect(await service.status(widget).pid == 4242)
}

@Test func loadingARunningAgentChangesNothing() async throws {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 0, stdout: runningPrint)
    let service = LaunchAgentService(paths: HelmrPaths(home: URL(fileURLWithPath: "/h")), commands: commands, uid: 501)
    try await service.load(widget)
    #expect(commands.calls.map { $0.arguments.first } == ["print"])
}

@Test func aFailedKickstartIsReported() async {
    let commands = launchctl(kickstartResult: CommandResult(exitCode: 1, stderr: "Could not kickstart service: 5\n"))
    let service = LaunchAgentService(paths: HelmrPaths(home: URL(fileURLWithPath: "/h")), commands: commands, uid: 501)
    await #expect(throws: ServiceError.launchctl("Could not kickstart service: 5")) { try await service.load(widget) }
}

/// Checks `condition` every 100 ms for up to `seconds`; returns whether it came true.
private func eventually(within seconds: Double = 20, _ condition: () async -> Bool) async -> Bool {
    for _ in 0..<Int(seconds * 10) {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(100))
    }
    return await condition()
}

/// Starts and stops a throwaway `sleep` service under a temporary home. Never a real runner.
@Test(.enabled(if: ProcessInfo.processInfo.environment["HELMR_LAUNCHD_TESTS"] == "1"))
func loadsRepairsAndUnloadsARealAgent() async throws {
    let id = UUID().uuidString.prefix(8).lowercased()
    let home = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/helmr-tests/\(id)")
    defer { try? FileManager.default.removeItem(at: home) }
    let paths = HelmrPaths(home: home)
    let config = RunnerConfig(owner: "helmr-test", repo: String(id), runnerName: "probe", labels: [])
    let root = paths.runnerRoot(config)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let script = root.appendingPathComponent("runsvc.sh")
    try "#!/bin/sh\nexec /bin/sleep 300\n".write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

    let service = LaunchAgentService(paths: paths, commands: ProcessCommandRunner(), uid: getuid())
    #expect(!service.isInstalled(config))
    try service.install(config)
    #expect(service.isInstalled(config))
    #expect(try service.repairSessionCreate(config) == false)

    try await service.load(config)
    let loaded = await service.status(config)
    #expect(loaded.loaded)
    #expect(loaded.pid != nil)
    try await service.load(config) // loading twice is not an error

    // The process exits. Without KeepAlive launchd keeps the job loaded and does not restart it.
    let firstPid = try #require(loaded.pid)
    #expect(kill(pid_t(firstPid), SIGTERM) == 0)
    #expect(await eventually { let status = await service.status(config); return status.loaded && status.pid == nil })
    try await service.load(config) // Start Runner
    #expect(await eventually { let pid = await service.status(config).pid; return pid != nil && pid != firstPid })

    // Someone ran `svc.sh install`: the key is back.
    let plistURL = paths.plistURL(config)
    var plist = try #require(PropertyListSerialization.propertyList(
        from: Data(contentsOf: plistURL), format: nil) as? [String: Any])
    plist["SessionCreate"] = true
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: plistURL)
    #expect(try service.repairSessionCreate(config) == true)
    #expect(!LaunchAgentPlist.hasSessionCreate(try Data(contentsOf: plistURL)))

    try await service.unload(config)
    #expect(await service.status(config) == ServiceStatus(loaded: false, pid: nil, lastExitCode: nil))
    try await service.unload(config) // unloading twice is not an error

    try await service.uninstall(config)
    #expect(!FileManager.default.fileExists(atPath: plistURL.path))
    #expect(!service.isInstalled(config))
}
