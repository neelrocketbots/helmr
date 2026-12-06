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

/// The entrypoint script, as the Containerfile's `printf` writes it: one quoted argument per line.
private func entrypoint(_ containerfile: String) throws -> [String] {
    let start = try #require(containerfile.range(of: "RUN printf '%s\\n' "))
    let end = try #require(containerfile.range(of: " > /usr/local/bin/helmr-entrypoint", range: start.upperBound..<containerfile.endIndex))
    return containerfile[start.upperBound..<end.lowerBound].split(separator: "'", omittingEmptySubsequences: false)
        .enumerated().filter { $0.offset % 2 == 1 }.map { String($0.element) }
}

@Test func theEntrypointCopiesTheRunnersOutputToAConsoleFileInTheContainer() throws {
    let text = try #require(RunnerImage.bundledContainerfile())
    #expect(RunnerImage.consoleFile == "/home/runner/.helmr/console.log")
    #expect(try entrypoint(text) == [
        "#!/bin/bash",
        "set -eu",
        // The credential reaches the runner as an argument from the environment, never as a value
        // here, and is gone from the environment before anything else starts.
        #"config="$HELMR_JITCONFIG""#,
        "unset HELMR_JITCONFIG",
        "mkdir -p /home/runner/.helmr",
        "exec > >(tee -a \(RunnerImage.consoleFile)) 2>&1",
        "console=$!",
        // A stop signal goes to the runner, also one that comes before the runner started.
        #"forward() { pending=$1; [ -z "${runner:-}" ] || kill -s "$1" "$runner" 2>/dev/null || true; }"#,
        #"trap "forward TERM" TERM"#,
        #"trap "forward INT" INT"#,
        "cd /home/runner/actions-runner",
        // Job control, so the runner in the background does not ignore SIGINT.
        "set -m +e",
        #"./run.sh --jitconfig "$config" &"#,
        "runner=$!",
        #"[ -z "${pending:-}" ] || kill -s "$pending" "$runner" 2>/dev/null"#,
        #"while kill -0 "$runner" 2>/dev/null; do wait "$runner"; done"#,
        #"wait "$runner""#,
        "code=$?",
        // The runner's last lines reach the container's output and the file before it ends; a
        // process left holding the output cannot keep the container up more than 5 seconds.
        "exec >&- 2>&-",
        #"(sleep 5; kill "$console" 2>/dev/null) &"#,
        #"wait "$console""#,
        #"exit "$code""#,
    ])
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
    #expect(await builds.use("old", runner: "c", engineKey: "docker-desktop:desktop-linux").isEmpty)
    #expect(await builds.use("new", runner: "a", engineKey: "colima").isEmpty) // b still uses old
    #expect(await builds.use("new", runner: "b", engineKey: "colima") == ["old"])
    #expect(await builds.forget(runner: "a", engineKey: "colima").isEmpty)
    #expect(await builds.forget(runner: "b", engineKey: "colima") == ["new"])
    #expect(await builds.forget(runner: "c", engineKey: "docker-desktop:desktop-linux") == ["old"])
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
