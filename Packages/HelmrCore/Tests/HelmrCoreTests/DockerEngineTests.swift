import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

private let spec = ContainerSpec(
    name: "helmr-acme-widget-1a2b3c4d", image: "helmr-runner:2.338.2-0123456789ab",
    labels: [ContainerLabels.runner: "actions.runner.acme-widget.Mac-widget", ContainerLabels.runnerID: "23"],
    environment: ["HELMR_JITCONFIG": "c2VjcmV0LWNyZWRlbnRpYWxz"], cpus: 2, memoryGB: 6)

/// `docker inspect --type container` from Docker 28, cut to the fields Helmr reads.
private let inspected = #"""
[{"Id":"4f1c0d9a","Name":"/helmr-acme-widget-1a2b3c4d","State":{"Status":"running","Running":true,"ExitCode":0},
  "Config":{"Image":"helmr-runner:2.338.2-0123456789ab","Labels":{"app.helmr.runner":"actions.runner.acme-widget.Mac-widget","app.helmr.runner-id":"23"}}},
 {"Id":"77aa","Name":"/helmr-acme-widget-99999999","State":{"Status":"exited","Running":false,"ExitCode":2},
  "Config":{"Labels":{"app.helmr.runner":"actions.runner.acme-widget.Mac-widget"}}},
 {"Id":"88bb","Name":"/helmr-acme-widget-55555555","State":{"Status":"created","Running":false,"ExitCode":0},
  "Config":{"Labels":null}}]
"""#

private let dockerPath = URL(fileURLWithPath: "/opt/homebrew/bin/docker")
private let colimaPath = URL(fileURLWithPath: "/opt/homebrew/bin/colima")
private let kiriPath = URL(fileURLWithPath: "/Users/me/.kiri/bin/kiri")

private func engine(_ kind: EngineKind = .colima, context: String = "colima", commands: FakeCommands = FakeCommands(),
                    launcher: FakeLauncher = FakeLauncher(), apps: Set<String> = [], colima: URL? = colimaPath,
                    kiri: URL? = kiriPath, pauses: Counter = Counter()) -> DockerEngine {
    DockerEngine(kind: kind, context: context, docker: dockerPath, colima: colima, kiri: kiri, commands: commands,
                 launcher: launcher, fileExists: { apps.contains($0) }, pause: { _ in pauses.increment() })
}

@Test func runsInTheNamedContextWithTheConfigurationByNameOnly() async throws {
    let launcher = FakeLauncher()
    _ = try await engine(.dockerDesktop, context: "desktop-linux", launcher: launcher).run(spec)
    let launch = try #require(launcher.launches.first)
    #expect(launch.executable == "/opt/homebrew/bin/docker")
    #expect(launch.arguments == [
        "--context", "desktop-linux", "run", "--name", "helmr-acme-widget-1a2b3c4d",
        "--label", "app.helmr.runner=actions.runner.acme-widget.Mac-widget", "--label", "app.helmr.runner-id=23",
        "--cpus", "2", "--memory", "6g", "--init", "--sig-proxy=false", "--pull", "never", "--env", "HELMR_JITCONFIG",
        "helmr-runner:2.338.2-0123456789ab",
    ])
    #expect(!launch.arguments.joined(separator: " ").contains("c2VjcmV0"))
    #expect(!launch.arguments.contains("--privileged") && !launch.arguments.contains("-v")
        && !launch.arguments.contains("--volume") && !launch.arguments.contains("--cap-add"))
    #expect(launch.environment == spec.environment)
}

@Test(.timeLimit(.minutes(1))) func everyCommandNamesTheContext() async throws {
    let commands = FakeCommands()
    commands.respond = { call in
        if call.arguments.contains("ps") { return CommandResult(exitCode: 0, stdout: "a\nb\n") }
        if call.arguments.contains("inspect") { return CommandResult(exitCode: 0, stdout: inspected) }
        return CommandResult(exitCode: 0)
    }
    let launcher = FakeLauncher()
    launcher.play = { $0.end(0) }
    let docker = engine(.dockerDesktop, context: "desktop-linux", commands: commands, launcher: launcher)
    try await docker.buildImage(tag: "t", context: URL(fileURLWithPath: "/ctx"), arguments: ["A": "1"])
    #expect(try await docker.imageExists("t"))
    try await docker.deleteImage("t")
    try await docker.stop("c1")
    try await docker.delete("c1")
    _ = try await docker.containers(labelled: "actions.runner.acme-widget.Mac-widget")
    #expect(launcher.launches.map(\.arguments) == [
        ["--context", "desktop-linux", "build", "--tag", "t", "--file", "/ctx/Containerfile", "--build-arg", "A=1", "/ctx"],
    ])
    #expect(commands.calls.map(\.arguments) == [
        ["--context", "desktop-linux", "image", "inspect", "t"],
        ["--context", "desktop-linux", "image", "rm", "t"],
        ["--context", "desktop-linux", "stop", "--time", "10", "c1"],
        ["--context", "desktop-linux", "rm", "c1"],
        ["--context", "desktop-linux", "ps", "--all", "--filter",
         "label=app.helmr.runner=actions.runner.acme-widget.Mac-widget", "--format", "{{.Names}}"],
        ["--context", "desktop-linux", "inspect", "--type", "container", "a", "b"],
    ])
    #expect(commands.calls.allSatisfy { $0.executable == "/opt/homebrew/bin/docker" })
}

/// Kiri 0.3.2's own BuildKit builder fetches packages at about 50 KB/s, so a Kiri build uses the
/// daemon's classic builder; the other engines keep BuildKit.
@Test func kiriBuildsWithTheDaemonsClassicBuilder() async throws {
    for (kind, context, expected) in [(EngineKind.kiri, "kiri", "0"), (.colima, "colima", nil)] {
        let launcher = FakeLauncher()
        launcher.play = { $0.end(0) }
        try await engine(kind, context: context, launcher: launcher)
            .buildImage(tag: "t", context: URL(fileURLWithPath: "/ctx"), arguments: [:])
        #expect(launcher.launches.first?.environment["DOCKER_BUILDKIT"] == expected)
        #expect(launcher.launches.first?.environment["BUILDKIT_PROGRESS"] == "plain")
    }
}

@Test func readsNamesLabelsStatesAndExitCodes() throws {
    let found = try DockerEngine.parseInspect(inspected)
    #expect(found.map(\.id) == ["helmr-acme-widget-1a2b3c4d", "helmr-acme-widget-99999999", "helmr-acme-widget-55555555"])
    #expect(found.map(\.state) == [.running, .exited(2), .other("created")])
    #expect(found[0].labels[ContainerLabels.runnerID] == "23")
    #expect(found[2].labels.isEmpty)
    #expect(throws: EngineError.self) { try DockerEngine.parseInspect("Error: No such container") }
}

@Test func noContainersMeansNoInspect() async throws {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 0, stdout: "")
    #expect(try await engine(commands: commands).containers(labelled: "x").isEmpty)
    #expect(commands.calls.count == 1)
}

@Test func colimaIsCheckedAndStartedWithTheUsersOwnProfile() async throws {
    let commands = FakeCommands()
    try await engine(context: "colima-work", commands: commands).start()
    #expect(commands.calls.map(\.executable) == ["/opt/homebrew/bin/colima", "/opt/homebrew/bin/colima"])
    #expect(commands.calls.map(\.arguments) == [["start", "--profile", "work", "--activate=false"], ["status", "--profile", "work"]])
    #expect(DockerEngine.colimaProfile(context: "colima") == "default")
}

@Test func kiriIsCheckedAndStartedWithItsOwnCLI() async throws {
    let commands = FakeCommands()
    try await engine(.kiri, context: "kiri", commands: commands).start()
    #expect(commands.calls.map(\.executable) == [kiriPath.path, kiriPath.path])
    #expect(commands.calls.map(\.arguments) == [["engine", "start"], ["engine", "status"]])
}

@Test func aKiriThatFailsToStartSaysWhy() async {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 1, stderr: "virtualization unavailable\n")
    await #expect(throws: EngineError.notRunning("virtualization unavailable")) {
        try await engine(.kiri, context: "kiri", commands: commands).start()
    }
}

@Test func dockerDesktopIsOpenedAndWaitedFor() async throws {
    let commands = FakeCommands()
    let infos = Counter()
    commands.respond = { call in
        guard call.arguments.contains("info") else { return CommandResult(exitCode: 0) }
        infos.increment()
        return CommandResult(exitCode: infos.value < 3 ? 1 : 0) // answers on the third look
    }
    let pauses = Counter()
    try await engine(.dockerDesktop, context: "desktop-linux", commands: commands,
                     apps: ["/Applications/Docker.app"], pauses: pauses).start()
    #expect(commands.calls.first?.executable == "/usr/bin/open")
    #expect(commands.calls.first?.arguments == ["-g", "-a", "Docker"])
    #expect(pauses.value == 2)
}

@Test func anEngineThatNeverAnswersIsNotRunning() async {
    let commands = FakeCommands()
    commands.respond = { call in CommandResult(exitCode: call.arguments.contains("info") ? 1 : 0) }
    await #expect(throws: EngineError.notRunning("it did not start within two minutes")) {
        try await engine(.dockerDesktop, context: "desktop-linux", commands: commands, apps: ["/Applications/Docker.app"]).start()
    }
}

@Test func installedMeansTheAppOrColimaAndTheDockerCLI() {
    #expect(engine(.dockerDesktop, apps: ["/Applications/Docker.app"]).isInstalled())
    #expect(!engine(.dockerDesktop, apps: []).isInstalled())
    #expect(engine(.colima).isInstalled())
    #expect(!engine(.colima, colima: nil).isInstalled())
    #expect(engine(.kiri).isInstalled())
    #expect(!engine(.kiri, kiri: nil).isInstalled())
    let noCLI = DockerEngine(kind: .dockerDesktop, context: "desktop-linux", docker: nil, colima: nil, commands: FakeCommands(),
                             launcher: FakeLauncher(), fileExists: { _ in true })
    #expect(!noCLI.isInstalled())
}

@Test func theCapacityIsTheVirtualMachines() async {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 0, stdout: "2 2063925248\n")
    let capacity = await engine(commands: commands).capacity()
    #expect(capacity?.cpus == 2 && capacity?.memoryGB == 2)
    #expect(commands.calls.first?.arguments == ["--context", "colima", "info", "--format", "{{.NCPU}} {{.MemTotal}}"])
}

/// Kiri 0.3.2's `docker info` says MemTotal 0; its own status has the VM's real size.
@Test func kirisCapacityComesFromKiriNotDockerInfo() async {
    let commands = FakeCommands()
    commands.respond = { call in
        call.executable == kiriPath.path
            ? CommandResult(exitCode: 0, stdout: #"{"state":"asleep","stopped":false,"cpus":2,"memory_bytes":8589934592}"#)
            : CommandResult(exitCode: 0, stdout: "2 0\n")
    }
    let capacity = await engine(.kiri, context: "kiri", commands: commands).capacity()
    #expect(capacity?.cpus == 2 && capacity?.memoryGB == 8)
    #expect(commands.calls.map(\.arguments) == [["engine", "status", "--json"]])
}

@Test func anEngineReportingNoMemoryHasNoKnownCapacity() async {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 0, stdout: "2 0\n")
    #expect(await engine(commands: commands).capacity() == nil)
}

@Test func theDockerCLIIsFoundWhereEachEngineInstallsIt() {
    let desktop = "/Applications/Docker.app/Contents/Resources/bin/docker"
    #expect(DockerCLI.locate(isExecutable: { $0 == desktop })?.path == desktop)
    #expect(DockerCLI.locate(isExecutable: { _ in true })?.path == "/opt/homebrew/bin/docker")
    #expect(DockerCLI.locate(isExecutable: { _ in false }) == nil)
    #expect(DockerCLI.locateColima(isExecutable: { $0 == "/usr/local/bin/colima" })?.path == "/usr/local/bin/colima")
    let kiriDocker = NSHomeDirectory() + "/.kiri/bin/docker"
    #expect(DockerCLI.locate(isExecutable: { $0 == kiriDocker })?.path == kiriDocker)
    let kiri = NSHomeDirectory() + "/.kiri/bin/kiri"
    #expect(DockerCLI.locateKiri(isExecutable: { _ in true })?.path == kiri)
    #expect(DockerCLI.locateKiri(isExecutable: { $0 == "/opt/homebrew/bin/kiri" })?.path == "/opt/homebrew/bin/kiri")
    #expect(DockerCLI.locateKiri(isExecutable: { _ in false }) == nil)
}

@Test func dockerInspectFindsTheContainerOrNothing() async throws {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 0, stdout: inspected)
    #expect(try await engine(commands: commands).inspect("helmr-acme-widget-1a2b3c4d")?.state == .running)
    for stderr in ["Error: No such container: gone", "Error: No such object: gone"] {
        commands.result = CommandResult(exitCode: 1, stderr: stderr)
        #expect(try await engine(commands: commands).inspect("gone") == nil)
    }
}

@Test func anyOtherDockerInspectFailureIsAnErrorNotAMissingContainer() async {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 1, stderr: "Cannot connect to the Docker daemon\n")
    await #expect(throws: EngineError.command("Cannot connect to the Docker daemon")) {
        try await engine(commands: commands).inspect("c1")
    }
    commands.result = CommandResult(exitCode: 3)
    await #expect(throws: EngineError.command("exit code 3")) { try await engine(commands: commands).inspect("c1") }
}

@Test func followsALogInTheNamedContext() async throws {
    let launcher = FakeLauncher()
    _ = try await engine(.dockerDesktop, context: "desktop-linux", launcher: launcher).follow("c1")
    let launch = try #require(launcher.launches.first)
    #expect(launch.executable == "/opt/homebrew/bin/docker")
    #expect(launch.arguments == ["--context", "desktop-linux", "logs", "--follow", "c1"])
}

@Test func listsOnlyTheTagsOfTheRunnerRepositoryInTheContext() async throws {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 0, stdout: """
        helmr-runner:2.338.2-0123456789ab
        helmr-runner:<none>
        helmr-runner:2.300.0-0123456789ab
        ubuntu:24.04

        """)
    let tags = try await engine(.dockerDesktop, context: "desktop-linux", commands: commands).images(repository: "helmr-runner")
    #expect(commands.calls.map(\.arguments) == [
        ["--context", "desktop-linux", "image", "ls", "helmr-runner", "--format", "{{.Repository}}:{{.Tag}}"],
    ])
    #expect(tags == ["helmr-runner:2.338.2-0123456789ab", "helmr-runner:2.300.0-0123456789ab"])
}

@Test func listsEveryContainerHelmrMadeInTheContext() async throws {
    let commands = FakeCommands()
    commands.respond = { call in
        if call.arguments.contains("ps") { return CommandResult(exitCode: 0, stdout: "a\nb\n") }
        return CommandResult(exitCode: 0, stdout: inspected)
    }
    let found = try await engine(commands: commands).helmrContainers()
    #expect(commands.calls.map(\.arguments) == [
        ["--context", "colima", "ps", "--all", "--filter", "label=app.helmr.runner", "--format", "{{.Names}}"],
        ["--context", "colima", "inspect", "--type", "container", "a", "b"],
    ])
    #expect(found.count == 3)
}

@Test func anImageOrContainerAlreadyGoneIsNotAFailure() async throws {
    let commands = FakeCommands()
    commands.respond = { call in
        if call.arguments.contains("rm") {
            return CommandResult(exitCode: 1, stderr: "Error response from daemon: No such image: helmr-runner:x\n")
        }
        if call.arguments.contains("ps") { return CommandResult(exitCode: 0, stdout: "a\ngone\n") }
        // Another runner deleted `gone` between the two calls: the rest are still printed.
        return CommandResult(exitCode: 1, stdout: inspected, stderr: "Error: No such object: gone\n")
    }
    let docker = engine(commands: commands)
    try await docker.deleteImage("helmr-runner:x")
    #expect(try await docker.helmrContainers().count == 3)

    commands.respond = { _ in CommandResult(exitCode: 1, stderr: "Error response from daemon: conflict: image is in use\n") }
    await #expect(throws: EngineError.self) { try await docker.deleteImage("helmr-runner:x") }
    commands.respond = { call in
        call.arguments.contains("ps") ? CommandResult(exitCode: 0, stdout: "a\n")
            : CommandResult(exitCode: 1, stderr: "Cannot connect to the Docker daemon\n")
    }
    await #expect(throws: EngineError.self) { try await docker.helmrContainers() }
}

/// `docker inspect --type container` for a stray container started from alpine and a runner's
/// container: `Config.Image` is the reference it was started with, `Image` the image's ID.
private let inspectedWithImages = #"""
[{"Id":"c0ffee11","Created":"2026-12-05T10:08:40.1Z","Name":"/helmr-probe",
  "State":{"Status":"exited","Running":false,"ExitCode":4},
  "Image":"sha256:d9e853e87e55526f6b2917df91a2115c36dd7c696a35be12163d44e6e2a4b6bc",
  "Config":{"Hostname":"c0ffee11","Image":"alpine:3.20","Labels":{"app.helmr.runner":"probe"}}},
 {"Id":"4f1c0d9a","Created":"2026-12-06T07:26:32.5Z","Name":"/helmr-acme-widget-4714af98",
  "State":{"Status":"running","Running":true,"ExitCode":0},
  "Image":"sha256:5be0d1c3a2f4e6b7980a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60",
  "Config":{"Hostname":"4f1c0d9a","Image":"docker.io/library/helmr-runner:2.338.2-796cd0a9769d",
            "Labels":{"app.helmr.runner":"actions.runner.acme-widget.Mac-widget","app.helmr.runner-id":"59"}}},
 {"Id":"9d9d","Name":"/by-id","State":{"Status":"exited","Running":false,"ExitCode":0},
  "Image":"sha256:5be0d1c3a2f4e6b7980a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60",
  "Config":{"Image":"sha256:5be0d1c3a2f4e6b7980a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60","Labels":{"app.helmr.runner":"probe"}}}]
"""#

@Test func readsTheImageEachDockerContainerWasStartedFrom() throws {
    let found = try DockerEngine.parseInspect(inspectedWithImages)
    #expect(found.map(\.id) == ["helmr-probe", "helmr-acme-widget-4714af98", "by-id"])
    // Started by image ID: which tag that was is unknown.
    #expect(found.map(\.image) == ["alpine:3.20", "helmr-runner:2.338.2-796cd0a9769d", nil])
    #expect(try DockerEngine.parseInspect(inspected).map(\.image) == ["helmr-runner:2.338.2-0123456789ab", nil, nil])
}

/// `docker inspect` carries the container's environment, and with it a just-in-time
/// configuration: output Helmr cannot read is never quoted, only where reading it failed.
@Test func unreadableInspectOutputIsNeverQuoted() {
    let secret = "SECRETJITCONFIG"
    let inspected = #"[{"Name":"/helmr-a","Config":{"Env":["HELMR_JITCONFIG=\#(secret)"],"Labels":{}},"State":{}}]"#
    #expect(throws: EngineError.command("unreadable docker inspect output (at [0].State.Status)")) {
        try DockerEngine.parseInspect(inspected)
    }
    #expect(throws: EngineError.command("unreadable docker inspect output (not JSON)")) {
        try DockerEngine.parseInspect("\(secret) is not JSON")
    }
}
