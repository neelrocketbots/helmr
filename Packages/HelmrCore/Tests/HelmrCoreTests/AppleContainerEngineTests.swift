import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

private let spec = ContainerSpec(
    name: "helmr-acme-widget-1a2b3c4d", image: "helmr-runner:2.338.2-0123456789ab",
    labels: [ContainerLabels.runner: "actions.runner.acme-widget.Mac-widget", ContainerLabels.runnerID: "23",
             ContainerLabels.startedAt: "1800000000"],
    environment: ["HELMR_JITCONFIG": "c2VjcmV0LWNyZWRlbnRpYWxz"], cpus: 4, memoryGB: 8)

/// `container list --all --format json` as container 1.7.1 prints it, cut to the fields Helmr reads,
/// with one container in each shape of `status`.
private let listed = #"""
[{"configuration":{"id":"helmr-acme-widget-1a2b3c4d","labels":{"app.helmr.runner":"actions.runner.acme-widget.Mac-widget","app.helmr.runner-id":"23","app.helmr.started":"1800000000"},"image":{"reference":"helmr-runner:2.338.2-0123456789ab"}},"status":"running","networks":[]},
 {"configuration":{"id":"helmr-acme-widget-99999999","labels":{"app.helmr.runner":"actions.runner.acme-widget.Mac-widget"}},"status":{"state":"stopped"}},
 {"configuration":{"id":"someone-elses","labels":{}},"status":"running"},
 {"configuration":{"id":"no-labels-at-all"},"status":"creating"}]
"""#

private func engine(_ commands: FakeCommands = FakeCommands(), launcher: FakeLauncher = FakeLauncher(),
                    installed: Bool = true) -> AppleContainerEngine {
    AppleContainerEngine(commands: commands, launcher: launcher, fileExists: { _ in installed })
}

@Test func runsAContainerInTheForegroundWithTheConfigurationByNameOnly() async throws {
    let launcher = FakeLauncher()
    _ = try await engine(launcher: launcher).run(spec)
    let launch = try #require(launcher.launches.first)
    #expect(launch.executable == "/usr/local/bin/container")
    #expect(launch.arguments == [
        "run", "--progress", "none", "--name", "helmr-acme-widget-1a2b3c4d",
        "--label", "app.helmr.runner=actions.runner.acme-widget.Mac-widget",
        "--label", "app.helmr.runner-id=23", "--label", "app.helmr.started=1800000000",
        "--cpus", "4", "--memory", "8G", "--init", "--env", "HELMR_JITCONFIG",
        "helmr-runner:2.338.2-0123456789ab",
    ])
    #expect(!launch.arguments.joined(separator: " ").contains("c2VjcmV0"))
    #expect(!launch.arguments.contains("-d") && !launch.arguments.contains("--detach"))
    #expect(!launch.arguments.contains("--rm"))
    #expect(launch.environment == ["HELMR_JITCONFIG": "c2VjcmV0LWNyZWRlbnRpYWxz"])
}

@Test func buildsFromTheContainerfileWithItsArguments() async throws {
    let commands = FakeCommands()
    try await engine(commands).buildImage(
        tag: "helmr-runner:2.338.2-0123456789ab", context: URL(fileURLWithPath: "/h/.helmr/_image"),
        arguments: ["RUNNER_VERSION": "2.338.2", "RUNNER_SHA256": "9f8e"])
    #expect(commands.calls.map(\.arguments) == [[
        "build", "--tag", "helmr-runner:2.338.2-0123456789ab", "--file", "/h/.helmr/_image/Containerfile",
        "--build-arg", "RUNNER_SHA256=9f8e", "--build-arg", "RUNNER_VERSION=2.338.2", "/h/.helmr/_image",
    ]])
}

@Test func everyOtherCommandLine() async throws {
    let commands = FakeCommands()
    commands.respond = { call in
        switch call.arguments.first {
        case "list", "inspect": CommandResult(exitCode: 0, stdout: listed)
        case "system": CommandResult(exitCode: 0, stdout: "apiserver is running\n")
        default: CommandResult(exitCode: 0)
        }
    }
    let launcher = FakeLauncher()
    let apple = engine(commands, launcher: launcher)
    #expect(await apple.isRunning())
    try await apple.start()
    #expect(try await apple.imageExists("helmr-runner:x"))
    try await apple.deleteImage("helmr-runner:x")
    try await apple.stop("c1")
    try await apple.delete("c1")
    _ = try await apple.follow("c1")
    #expect(commands.calls.map(\.arguments) == [
        ["system", "status"],
        ["system", "start", "--enable-kernel-install"], ["system", "status"],
        ["image", "inspect", "helmr-runner:x"],
        ["image", "delete", "helmr-runner:x"],
        ["stop", "c1"], ["delete", "c1"],
    ])
    #expect(launcher.launches.map(\.arguments) == [["logs", "--follow", "c1"]])
    #expect(await apple.capacity() == nil)
}

@Test func listsOnlyThisRunnersContainersInEitherStatusShape() async throws {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 0, stdout: listed)
    let found = try await engine(commands).containers(labelled: "actions.runner.acme-widget.Mac-widget")
    #expect(commands.calls.map(\.arguments) == [["list", "--all", "--format", "json"]])
    #expect(found.map(\.id) == ["helmr-acme-widget-1a2b3c4d", "helmr-acme-widget-99999999"])
    #expect(found.map(\.state) == [.running, .exited(nil)])
    #expect(found[0].labels[ContainerLabels.runnerID] == "23")
    #expect(try AppleContainerEngine.parseContainers(listed).last?.state == .other("creating"))
}

@Test func inspectFindsTheContainerOrNothing() async throws {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 0, stdout: listed)
    #expect(try await engine(commands).inspect("helmr-acme-widget-1a2b3c4d")?.state == .running)
    commands.result = CommandResult(exitCode: 1, stderr: "Error: container not found")
    #expect(try await engine(commands).inspect("gone") == nil)
    commands.result = CommandResult(exitCode: 1, stderr: "Error: XPC connection error\n")
    await #expect(throws: EngineError.command("Error: XPC connection error")) { try await engine(commands).inspect("c1") }
}

@Test func failuresSayWhatTheCLISaid() async {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 1, stderr: "Error: XPC connection error\n")
    await #expect(throws: EngineError.command("Error: XPC connection error")) { try await engine(commands).stop("c1") }
    commands.result = CommandResult(exitCode: 1)
    #expect(!(await engine(commands).isRunning()))
    #expect(try! AppleContainerEngine.parseContainers("[]").isEmpty)
    #expect(throws: EngineError.self) { try AppleContainerEngine.parseContainers("not json") }
    #expect(AppleContainerEngine.saysRunning(CommandResult(exitCode: 0, stdout: "apiserver is not running")) == false)
}

@Test func notInstalledMeansNotRunningAndNoStart() async {
    let commands = FakeCommands()
    let apple = engine(commands, installed: false)
    #expect(!apple.isInstalled())
    #expect(!(await apple.isRunning()))
    await #expect(throws: EngineError.notInstalled) { try await apple.start() }
    #expect(commands.calls.isEmpty)
}

@Test func followDoesNotEndByItselfSoTheSupervisorPollsInspect() {
    #expect(!engine().followEndsWhenContainerExits)
}
