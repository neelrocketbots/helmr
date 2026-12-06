import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

private let release = RunnerRelease(version: "2.338.2", assetURL: URL(string: "https://example.test/linux-arm64")!,
                                    sha256: "9f8e")

@Test func theTagIsTheRunnerVersionAndTheContainerfilesHash() {
    let image = RunnerImage(runnerVersion: "2.338.2", containerfile: "FROM ubuntu:24.04\n")
    // shasum -a 256 of "FROM ubuntu:24.04\n", first 12 digits.
    #expect(image.containerfileHash == "da2fe84f2c45")
    #expect(image.tag == "helmr-runner:2.338.2-da2fe84f2c45")
    #expect(RunnerImage(runnerVersion: "2.339.0", containerfile: "FROM ubuntu:24.04\n").tag != image.tag)
    #expect(RunnerImage(runnerVersion: "2.338.2", containerfile: "FROM ubuntu:24.10\n").tag != image.tag)
    #expect(RunnerImage.runnerVersion(fromTag: image.tag) == "2.338.2")
    #expect(RunnerImage.runnerVersion(fromTag: "ubuntu:24.04") == nil)
    #expect(RunnerImage.runnerVersion(fromTag: "helmr-runner:latest") == nil)
    #expect(RunnerImage.runnerVersion(fromTag: "helmr-runner:2.338.2") == nil)
}

@Test func theShippedContainerfileIsLeanAndChecksTheRunner() throws {
    let text = try #require(RunnerImage.bundledContainerfile())
    #expect(text.contains("FROM ubuntu:24.04"))
    #expect(text.contains(#"echo "$RUNNER_SHA256  runner.tar.gz" | sha256sum -c -"#))
    #expect(text.contains("./bin/installdependencies.sh"))
    #expect(text.contains("USER runner"))
    #expect(text.contains("NOPASSWD:ALL"))
    #expect(text.contains("unset HELMR_JITCONFIG"))
    for package in ["build-essential", "ca-certificates", "curl", "git", "jq", "sudo", "unzip", "xz-utils", "zip"] {
        #expect(text.contains(" \(package)"), "\(package)")
    }
    // No language toolchains, no Docker: those come from setup-* actions, or not at all.
    for absent in ["docker", "nodejs", "python3", "golang", "openjdk"] {
        #expect(!text.lowercased().contains(absent), "\(absent)")
    }
    // Only build arguments Helmr sets, and no BuildKit-only syntax, so Colima's classic builder works.
    #expect(Set(RunnerImage.buildArguments(release).keys) == ["RUNNER_VERSION", "RUNNER_URL", "RUNNER_SHA256"])
    #expect(!text.contains("--chmod") && !text.contains("<<"))
}

@Test func theEntrypointCopiesTheRunnersOutputToAConsoleFileInTheContainer() throws {
    let text = try #require(RunnerImage.bundledContainerfile())
    #expect(RunnerImage.consoleFile == "/home/runner/.helmr/console.log")
    // Bash, for the process substitution: the runner stays the process that gets the stop signal.
    let shebang = try #require(text.range(of: "'#!/bin/bash'"))
    let unset = try #require(text.range(of: "'unset HELMR_JITCONFIG'"))
    let tee = try #require(text.range(of: "'exec > >(tee -a \(RunnerImage.consoleFile)) 2>&1'"))
    let runner = try #require(text.range(of: #"'exec ./run.sh --jitconfig "$config"'"#))
    #expect(shebang.upperBound <= unset.lowerBound && unset.upperBound <= tee.lowerBound && tee.upperBound <= runner.lowerBound)
    #expect(text.contains("'mkdir -p /home/runner/.helmr'"))
    #expect(!text.contains("'#!/bin/sh'"))
    // The credential reaches the runner as an argument from the environment, never as a value here.
    #expect(text.contains(#"'config="$HELMR_JITCONFIG"'"#))
}

@Test func theContextHoldsOnlyTheContainerfile() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-context-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("left over".utf8).write(to: folder.appendingPathComponent("stale"))
    let context = try RunnerImage.prepareContext("FROM x\n", in: folder)
    #expect(try FileManager.default.contentsOfDirectory(atPath: context.path) == ["Containerfile"])
}

@Test(.timeLimit(.minutes(1))) func runnersOnOneEngineShareOneBuild() async throws {
    let engine = FakeContainerEngine()
    let gate = Gate()
    engine.buildGate = gate
    let builds = ImageBuilds(contextRoot: FileManager.default.temporaryDirectory.appendingPathComponent("helmr-ib-\(UUID().uuidString)"))
    let image = RunnerImage(runnerVersion: "2.338.2", containerfile: "FROM x\n")
    async let first: Void = builds.ensure(image, containerfile: "FROM x\n", release: release, on: engine, engineKey: "apple-container")
    await gate.reached()
    async let second: Void = builds.ensure(image, containerfile: "FROM x\n", release: release, on: engine, engineKey: "apple-container")
    var polls = 0
    while await builds.waitingCount(image, engineKey: "apple-container") < 2, polls < 100_000 {
        polls += 1
        await Task.yield()
    }
    #expect(await builds.waitingCount(image, engineKey: "apple-container") == 2)
    gate.open()
    try await first
    try await second
    #expect(engine.builds.map(\.tag) == [image.tag])
    #expect(engine.builds.first?.arguments == RunnerImage.buildArguments(release))

    try await builds.ensure(image, containerfile: "FROM x\n", release: release, on: engine, engineKey: "apple-container")
    #expect(engine.builds.count == 1) // it exists now
}

private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Int] = []
    func add(_ progress: BuildProgress) { lock.withLock { recorded.append(progress.step) } }
    var steps: [Int] { lock.withLock { recorded } }
}

@Test(.timeLimit(.minutes(1))) func everyRunnerWaitingOnABuildHearsItsProgress() async throws {
    let engine = FakeContainerEngine()
    let gate = Gate()
    engine.buildGate = gate
    engine.buildProgress = [BuildProgress(step: 1, total: 7), BuildProgress(step: 3, total: 7)]
    engine.lateBuildProgress = [BuildProgress(step: 6, total: 7)]
    let builds = ImageBuilds(contextRoot: FileManager.default.temporaryDirectory.appendingPathComponent("helmr-ib-\(UUID().uuidString)"))
    let image = RunnerImage(runnerVersion: "2.338.2", containerfile: "FROM x\n")
    let first = Heard(), second = Heard()
    async let one: Void = builds.ensure(image, containerfile: "FROM x\n", release: release, on: engine,
                                        engineKey: "apple-container", progress: first.add)
    await gate.reached()
    async let two: Void = builds.ensure(image, containerfile: "FROM x\n", release: release, on: engine,
                                        engineKey: "apple-container", progress: second.add)
    var polls = 0
    while await builds.waitingCount(image, engineKey: "apple-container") < 2, polls < 100_000 {
        polls += 1
        await Task.yield()
    }
    // A runner that joins hears at once how far the build has got.
    #expect(second.steps == [3])
    gate.open()
    try await one
    try await two
    #expect(first.steps == [1, 3, 6])
    #expect(second.steps == [3, 6])
}

@Test func aFailedBuildCanBeTriedAgain() async throws {
    let engine = FakeContainerEngine()
    engine.buildError = .command("no space left on device")
    let builds = ImageBuilds(contextRoot: FileManager.default.temporaryDirectory.appendingPathComponent("helmr-ib-\(UUID().uuidString)"))
    let image = RunnerImage(runnerVersion: "2.338.2", containerfile: "FROM x\n")
    await #expect(throws: EngineError.command("no space left on device")) {
        try await builds.ensure(image, containerfile: "FROM x\n", release: release, on: engine, engineKey: "k")
    }
    engine.buildError = nil
    try await builds.ensure(image, containerfile: "FROM x\n", release: release, on: engine, engineKey: "k")
    #expect(engine.images == [image.tag])
}

@Test func anImageGoesOnlyWhenNoRunnerOnItsEngineUsesIt() async {
    let builds = ImageBuilds(contextRoot: URL(fileURLWithPath: "/unused"))
    #expect(await builds.use("old", runner: "a", engineKey: "colima").isEmpty)
    #expect(await builds.use("old", runner: "b", engineKey: "colima").isEmpty)
    #expect(await builds.use("old", runner: "c", engineKey: "orbstack").isEmpty)
    #expect(await builds.use("new", runner: "a", engineKey: "colima").isEmpty) // b still uses old
    #expect(await builds.use("new", runner: "b", engineKey: "colima") == ["old"])
    #expect(await builds.forget(runner: "a", engineKey: "colima").isEmpty)
    #expect(await builds.forget(runner: "b", engineKey: "colima") == ["new"])
    #expect(await builds.forget(runner: "c", engineKey: "orbstack") == ["old"])
    #expect(ImageBuilds.engineKey(IsolatedSettings(engine: .colima, dockerContext: "colima-work")) == "colima:colima-work")
    #expect(ImageBuilds.engineKey(IsolatedSettings(engine: .appleContainer)) == "apple-container")
}

@Test func anImageBeingPreparedIsHeldUntilARunnerUsesIt() async throws {
    let engine = FakeContainerEngine()
    let gate = Gate()
    engine.buildGate = gate
    let builds = ImageBuilds(contextRoot: FileManager.default.temporaryDirectory.appendingPathComponent("helmr-ib-\(UUID().uuidString)"))
    let image = RunnerImage(runnerVersion: "2.338.2", containerfile: "FROM x\n")
    #expect(await builds.use("old", runner: "a", engineKey: "k").isEmpty)
    let build = Task { try await builds.ensure(image, containerfile: "FROM x\n", release: release, on: engine, engineKey: "k") }
    await gate.reached()
    #expect(await builds.held(engineKey: "k") == ["old", image.tag]) // while it builds
    #expect(await builds.held(engineKey: "other").isEmpty)
    gate.open()
    try await build.value
    #expect(await builds.held(engineKey: "k") == ["old", image.tag]) // built, and no runner has it yet
    #expect(await builds.use(image.tag, runner: "a", engineKey: "k") == ["old"])
    #expect(await builds.held(engineKey: "k") == [image.tag])
    #expect(await builds.forget(runner: "a", engineKey: "k") == [image.tag])
    #expect(await builds.held(engineKey: "k").isEmpty)

    engine.buildError = .command("no space left on device")
    let failed = RunnerImage(runnerVersion: "2.339.0", containerfile: "FROM x\n")
    _ = try? await builds.ensure(failed, containerfile: "FROM x\n", release: release, on: engine, engineKey: "k")
    #expect(await builds.held(engineKey: "k").isEmpty) // a failed build holds nothing
}
