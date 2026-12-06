import Foundation
import Testing
@testable import HelmrCore

/// Real containers on a real engine. Off unless asked for, and off in CI: GitHub's hosted macOS
/// runners have no nested virtualisation. Each run builds a small image, starts two containers,
/// and deletes all of it again.
///
///     HELMR_CONTAINER_TESTS=1 swift test --package-path Packages/HelmrCore --filter EngineIntegration
///     HELMR_DOCKER_TESTS=1 swift test --package-path Packages/HelmrCore --filter EngineIntegration
enum EngineIntegration {
    struct TimedOut: Error {}

    /// The value of `work`, or nil when it takes longer than `seconds`. Work that cannot be
    /// cancelled (a wait on a process) is left behind, not waited for.
    static func within<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async -> T) async -> T? {
        let once = Once<T?>()
        return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            once.install(continuation)
            Task { once.finish(await work()) }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                once.finish(nil)
            }
        }
    }

    /// Resumes its continuation with the first value it is given.
    private final class Once<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value, Never>?
        func install(_ continuation: CheckedContinuation<Value, Never>) { lock.withLock { self.continuation = continuation } }
        func finish(_ value: Value) {
            let taken = lock.withLock { () -> CheckedContinuation<Value, Never>? in
                defer { continuation = nil }
                return continuation
            }
            taken?.resume(returning: value)
        }
    }

    /// Reads lines until one equals `wanted`. False when the output ends first.
    static func waitForLine(_ wanted: String, in attachment: any ContainerAttachment) async -> Bool {
        for await line in attachment.lines where line == wanted { return true }
        return false
    }

    static func exercise(_ engine: any ContainerEngine) async throws {
        #expect(engine.isInstalled())
        if !(await engine.isRunning()) { try await engine.start() }
        #expect(await engine.isRunning())

        let short = String(UUID().uuidString.prefix(8)).lowercased()
        let tag = "helmr-it:\(short)"
        let label = "helmr-integration-\(short)"
        let context = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-it-\(short)")
        try FileManager.default.createDirectory(at: context, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: context) }
        try """
        FROM ubuntu:24.04
        ARG GREETING
        RUN echo "$GREETING" > /greeting
        CMD ["/bin/bash", "-c", "if [ -n \\"${HELMR_IT_CONSOLE:-}\\" ]; then mkdir -p /home/runner/.helmr; exec > >(tee -a \(RunnerImage.consoleFile)) 2>&1; fi; cat /greeting; echo ready; sleep ${HELMR_IT_SLEEP:-600}; echo done"]
        """.write(to: context.appendingPathComponent("Containerfile"), atomically: true, encoding: .utf8)

        try await engine.buildImage(tag: tag, context: context, arguments: ["GREETING": "hello from the build"])
        #expect(try await engine.imageExists(tag))

        /// `console`: the output also goes to the console file, as the runner image's entrypoint does it.
        func spec(_ name: String, sleep: Int, console: Bool = false) -> ContainerSpec {
            ContainerSpec(name: "\(label)-\(name)", image: tag, labels: [ContainerLabels.runner: label],
                          environment: ["HELMR_IT_SLEEP": String(sleep), "HELMR_IT_CONSOLE": console ? "1" : ""],
                          cpus: 1, memoryGB: 1)
        }

        // 1. A container outlives its CLI process. On container 1.7.1 `follow` does not end when it exits: the test detaches it.
        let first = spec("first", sleep: 15)
        let run = try await engine.run(first)
        let lines = await within(180) { () -> [String] in
            var seen: [String] = []
            for await line in run.lines {
                seen.append(line)
                if line == "ready" { break }
            }
            return seen
        }
        // A guard: `run` passes `--progress none`, but should the CLI print progress lines anyway, they are not the container's.
        #expect(lines?.filter { !$0.hasPrefix("[") } == ["hello from the build", "ready"], "the build argument and the variable by name reached the container")
        run.detach()
        _ = await run.exitCode()
        #expect(try await engine.inspect(first.name)?.state == .running, "killing the CLI must leave the container running")
        let follow = try await engine.follow(first.name)
        let followEnded = await within(60) { await follow.exitCode() } != nil
        if !followEnded { follow.detach() }
        #expect(followEnded == engine.followEndsWhenContainerExits,
                "follow \(followEnded ? "ends" : "does not end") when the container exits: set followEndsWhenContainerExits to \(followEnded)")
        if case .exited = try await engine.inspect(first.name)?.state {} else {
            Issue.record("the first container should have exited by itself")
        }

        // 2. Stopping a running container ends its CLI process and does not wedge it.
        let second = spec("second", sleep: 600)
        let running = try await engine.run(second)
        #expect(await within(180) { await waitForLine("ready", in: running) } == true)
        #expect(Set(try await engine.containers(labelled: label).map(\.id)) == [first.name, second.name])
        try await engine.stop(second.name)
        #expect(await within(90) { await running.exitCode() } != nil, "stop must end the foreground CLI")
        if case .exited = try await engine.inspect(second.name)?.state {} else {
            Issue.record("a stopped container must report that it exited")
        }

        // 3. What a container prints after its CLI was killed, as when Helmr quits, still reaches a
        // follow. Apple's container stops keeping the output then: its follow reads the console file.
        let third = spec("third", sleep: 25, console: true)
        let started = try await engine.run(third)
        #expect(await within(180) { await waitForLine("ready", in: started) } == true)
        started.detach()
        _ = await started.exitCode()
        let later = try await engine.follow(third.name)
        #expect(await within(120) { await waitForLine("done", in: later) } == true,
                "a line printed after the CLI was killed must reach the follow")
        if await within(60, { await later.exitCode() }) == nil { later.detach() }
        for _ in 0..<30 {
            if case .exited = try await engine.inspect(third.name)?.state { break }
            try await Task.sleep(for: .seconds(2))
        }

        // 4. Everything goes again.
        try await engine.delete(first.name)
        try await engine.delete(second.name)
        try await engine.delete(third.name)
        #expect(try await engine.inspect(second.name) == nil)
        #expect(try await engine.containers(labelled: label).isEmpty)
        try await engine.deleteImage(tag)
        #expect(try await !engine.imageExists(tag))
    }
}

@Suite(.serialized, .timeLimit(.minutes(20))) struct EngineIntegrationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HELMR_CONTAINER_TESTS"] == "1"))
    func appleContainer() async throws {
        try await EngineIntegration.exercise(AppleContainerEngine(commands: ProcessCommandRunner(), launcher: ProcessLauncher()))
    }
}

extension EngineIntegrationTests {
    /// The current Docker context, whichever engine serves it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HELMR_DOCKER_TESTS"] == "1"))
    func dockerCurrentContext() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let docker = try #require(DockerCLI.locate(home: home), "no docker CLI found")
        let current = try await ProcessCommandRunner().run(docker, ["context", "show"], environment: [:], cwd: nil, timeout: 15)
        let context = current.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind: EngineKind = context.hasPrefix("colima") ? .colima : context == "orbstack" ? .orbStack : .dockerDesktop
        try await EngineIntegration.exercise(DockerEngine(
            kind: kind, context: context, docker: docker, colima: DockerCLI.locateColima(),
            commands: ProcessCommandRunner(), launcher: ProcessLauncher()))
    }
}
