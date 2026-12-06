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

@Test(.timeLimit(.minutes(1))) func buildsFromTheContainerfileWithItsArguments() async throws {
    let launcher = FakeLauncher()
    launcher.play = { $0.end(0) }
    try await engine(launcher: launcher).buildImage(
        tag: "helmr-runner:2.338.2-0123456789ab", context: URL(fileURLWithPath: "/h/.helmr/_image"),
        arguments: ["RUNNER_VERSION": "2.338.2", "RUNNER_SHA256": "9f8e"])
    #expect(launcher.launches.map(\.arguments) == [[
        "build", "--progress", "plain", "--tag", "helmr-runner:2.338.2-0123456789ab", "--file", "/h/.helmr/_image/Containerfile",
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
        ["exec", "c1", "test", "-f", "/home/runner/.helmr/console.log"],
    ])
    #expect(launcher.launches.map(\.arguments) == [["exec", "c1", "tail", "-n", "+1", "-F", "/home/runner/.helmr/console.log"]])
    #expect(await apple.capacity() == nil)
}

/// container 1.7.1 stops keeping a container's output once the `container run` that started it is
/// gone, so `logs` would miss everything after a relaunch. The file holds all of it, from the start.
@Test func followReadsTheConsoleFileInsideTheContainer() async throws {
    let commands = FakeCommands()
    let launcher = FakeLauncher()
    _ = try await engine(commands, launcher: launcher).follow("helmr-acme-widget-1a2b3c4d")
    #expect(commands.calls.map(\.arguments) == [["exec", "helmr-acme-widget-1a2b3c4d", "test", "-f", RunnerImage.consoleFile]])
    #expect(launcher.launches.map(\.arguments) == [
        ["exec", "helmr-acme-widget-1a2b3c4d", "tail", "-n", "+1", "-F", RunnerImage.consoleFile],
    ])
    #expect(launcher.launches.first?.environment == [:])
}

/// A container from an image older than the console file: `tail -F` would wait for the file forever.
@Test func followReadsTheLogOfAContainerWithoutAConsoleFile() async throws {
    let commands = FakeCommands()
    let launcher = FakeLauncher()
    commands.result = CommandResult(exitCode: 1)
    _ = try await engine(commands, launcher: launcher).follow("c1")
    #expect(commands.calls.map(\.arguments) == [["exec", "c1", "test", "-f", RunnerImage.consoleFile]])
    #expect(launcher.launches.map(\.arguments) == [["logs", "--follow", "c1"]])

    commands.result = CommandResult(exitCode: 1, stderr: "\n") // nothing said: still a missing file
    _ = try await engine(commands, launcher: launcher).follow("c1")
    #expect(launcher.launches.map(\.arguments) == [["logs", "--follow", "c1"], ["logs", "--follow", "c1"]])
}

/// Only a plain "no such file" reads the log: a check that failed otherwise says nothing about the
/// image, and the log of a container from a new image would miss its later lines. The supervisor
/// tries the follow again at the next check.
@Test func aFollowWhoseCheckFailsIsNotTakenForAnOlderImage() async throws {
    let commands = FakeCommands()
    let launcher = FakeLauncher()
    commands.result = CommandResult(exitCode: 1, stderr: "Error: get failed: container c1 not found\n")
    await #expect(throws: EngineError.command("Error: get failed: container c1 not found")) {
        try await engine(commands, launcher: launcher).follow("c1")
    }
    commands.result = CommandResult(exitCode: 126)
    await #expect(throws: EngineError.command("exit code 126")) { try await engine(commands, launcher: launcher).follow("c1") }
    commands.error = CommandError.timedOut
    await #expect(throws: EngineError.timedOut("exec c1")) { try await engine(commands, launcher: launcher).follow("c1") }
    struct Unstartable: Error {}
    commands.error = Unstartable()
    await #expect(throws: Unstartable.self) { try await engine(commands, launcher: launcher).follow("c1") }
    #expect(launcher.launches.isEmpty)
    #expect(commands.calls.count == 4)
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

/// `container image list --format json` from container 1.7.1, cut to the fields Helmr reads, with
/// one image Helmr built and two it did not.
private let imageList = #"""
[{"configuration":{"creationDate":"2026-04-16T23:53:24Z","descriptor":{"digest":"sha256:d9e8","mediaType":"application/vnd.oci.image.index.v1+json","size":9226},"name":"docker.io/library/alpine:3.20"},"id":"d9e8","variants":[]},
 {"configuration":{"creationDate":"2026-12-05T10:00:00Z","descriptor":{"digest":"sha256:aa11","mediaType":"application/vnd.oci.image.index.v1+json","size":512},"name":"docker.io/library/helmr-runner:2.338.2-0123456789ab"},"id":"aa11","variants":[]},
 {"configuration":{"name":"helmr-runner:2.300.0-0123456789ab"},"id":"bb22"},
 {"configuration":{"name":"ghcr.io/someone/helmr-runner:1.0"},"id":"cc33"},
 {"configuration":{"name":"docker.io/library/helmr-runner-extra:1.0"},"id":"dd44"},
 {"configuration":{"name":"docker.io/library/ubuntu:24.04"},"id":"ee55"}]
"""#

@Test func listsOnlyTheTagsOfTheRunnerRepository() async throws {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 0, stdout: imageList)
    let tags = try await engine(commands).images(repository: "helmr-runner")
    #expect(commands.calls.map(\.arguments) == [["image", "list", "--format", "json"]])
    #expect(tags == ["helmr-runner:2.338.2-0123456789ab", "helmr-runner:2.300.0-0123456789ab"])
    #expect(try AppleContainerEngine.parseImages("[]", repository: "helmr-runner").isEmpty)
    #expect(throws: EngineError.self) { try AppleContainerEngine.parseImages("not json", repository: "helmr-runner") }
}

@Test func listsEveryContainerHelmrMadeForAnyRunner() async throws {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 0, stdout: listed)
    let found = try await engine(commands).helmrContainers()
    #expect(commands.calls.map(\.arguments) == [["list", "--all", "--format", "json"]])
    #expect(found.map(\.id) == ["helmr-acme-widget-1a2b3c4d", "helmr-acme-widget-99999999"])
}

@Test func anImageAlreadyGoneIsNotAFailure() async throws {
    // What container 1.7.1 prints when the image is not there; it says nothing of why.
    let refused = "Error: failed to delete one or more images: [\"helmr-runner:x\"]\n"
    let commands = FakeCommands()
    commands.respond = { call in
        call.arguments.first == "image" && call.arguments.dropFirst().first == "delete"
            ? CommandResult(exitCode: 1, stderr: refused)
            : CommandResult(exitCode: 1, stderr: "Error: image not found\n") // image inspect: it is gone
    }
    try await engine(commands).deleteImage("helmr-runner:x")
    #expect(commands.calls.map(\.arguments) == [["image", "delete", "helmr-runner:x"], ["image", "inspect", "helmr-runner:x"]])

    // Still there: the refusal stands.
    commands.respond = { call in
        call.arguments.dropFirst().first == "delete" ? CommandResult(exitCode: 1, stderr: refused) : CommandResult(exitCode: 0)
    }
    await #expect(throws: EngineError.command(#"Error: failed to delete one or more images: ["helmr-runner:x"]"#)) {
        try await engine(commands).deleteImage("helmr-runner:x")
    }
}

/// Two containers from `container list --all --format json` on a Mac with container 1.7.1, cut
/// to the fields around the image: a stopped probe started from alpine, and a runner's container.
private let listedWithImages = #"""
[{"configuration":{"creationDate":"2026-12-05T10:08:40Z","id":"helmr-probe",
   "image":{"descriptor":{"digest":"sha256:d9e853e87e55526f6b2917df91a2115c36dd7c696a35be12163d44e6e2a4b6bc",
                          "mediaType":"application/vnd.oci.image.index.v1+json","size":9226},
            "reference":"docker.io/library/alpine:3.20"},
   "labels":{"app.helmr.runner":"probe"},"platform":{"architecture":"arm64","os":"linux","variant":"v8"}},
  "id":"helmr-probe","status":{"networks":[],"startedDate":"2026-12-05T10:08:41Z","state":"stopped"}},
 {"configuration":{"creationDate":"2026-12-06T07:26:32Z","id":"helmr-acme-widget-4714af98",
   "image":{"descriptor":{"annotations":{"com.apple.containerization.image.name":"docker.io/library/helmr-runner:2.338.2-796cd0a9769d",
                                         "org.opencontainers.image.ref.name":"2.338.2-796cd0a9769d"},
                          "digest":"sha256:f6863ad2f11f3750abf3e977803047c17dab50a56ecb98631633cf241e757747",
                          "mediaType":"application/vnd.oci.image.index.v1+json","size":375},
            "reference":"docker.io/library/helmr-runner:2.338.2-796cd0a9769d"},
   "labels":{"app.helmr.image":"helmr-runner:2.338.2-796cd0a9769d","app.helmr.runner":"actions.runner.acme-widget.Mac-widget",
             "app.helmr.runner-id":"59","app.helmr.started":"1796541990"}},
  "id":"helmr-acme-widget-4714af98","status":{"networks":[],"startedDate":"2026-12-06T07:26:33Z","state":"running"}}]
"""#

@Test func readsTheImageEachAppleContainerWasStartedFrom() throws {
    let found = try AppleContainerEngine.parseContainers(listedWithImages)
    #expect(found.map(\.id) == ["helmr-probe", "helmr-acme-widget-4714af98"])
    #expect(found.map(\.image) == ["alpine:3.20", "helmr-runner:2.338.2-796cd0a9769d"])
    #expect(found.map(\.state) == [.exited(nil), .running])
    // A container listed without its image: unknown, not empty.
    #expect(try AppleContainerEngine.parseContainers(listed).map(\.image)
        == ["helmr-runner:2.338.2-0123456789ab", nil, nil, nil])
}

/// A later `container` that prints the image in another shape loses only the image, not the list.
@Test func anImageInAnUnexpectedShapeIsUnknownNotAnUnreadableList() throws {
    let found = try AppleContainerEngine.parseContainers(#"""
        [{"configuration":{"id":"a","labels":{"app.helmr.runner":"r"},"image":"docker.io/library/alpine:3.20"},"status":"stopped"},
         {"configuration":{"id":"b","labels":{"app.helmr.runner":"r"},"image":{"reference":7}},"status":"running"},
         {"configuration":{"id":"c","image":{"reference":"docker.io/library/alpine:3.20"}},"status":"running"}]
        """#)
    #expect(found.map(\.id) == ["a", "b", "c"])
    #expect(found.map(\.image) == [nil, nil, "alpine:3.20"])
    #expect(found.map(\.state) == [.exited(nil), .running, .running])
}

/// `container list` carries each container's environment, and with it a just-in-time
/// configuration: a list Helmr cannot read is never quoted, only where reading it failed.
@Test func anUnreadableListNeverQuotesTheEnginesOutput() {
    let secret = "SECRETJITCONFIG"
    let listed = #"[{"configuration":{"id":"helmr-a","initProcess":{"environment":["HELMR_JITCONFIG=\#(secret)"]},"labels":{}},"status":42}]"#
    for parse in [{ try AppleContainerEngine.parseContainers(listed) }, { try AppleContainerEngine.parseContainers("not json \(secret)") }] {
        do {
            _ = try parse()
            Issue.record("parsed")
        } catch let error as EngineError {
            #expect(!error.explanation(.appleContainer).contains(secret))
        } catch {
            Issue.record("\(error)")
        }
    }
    #expect(throws: EngineError.command("unreadable container list (at [0].status)")) {
        try AppleContainerEngine.parseContainers(listed)
    }
    let images = #"[{"configuration":{"name":42,"secret":"\#(secret)"}}]"#
    #expect(throws: EngineError.command("unreadable image list (at [0].configuration.name)")) {
        try AppleContainerEngine.parseImages(images, repository: "helmr-runner")
    }
}
