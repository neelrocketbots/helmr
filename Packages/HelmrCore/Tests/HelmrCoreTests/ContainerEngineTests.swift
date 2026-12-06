import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

private func collect(_ attachment: any ContainerAttachment) async -> [String] {
    var lines: [String] = []
    for await line in attachment.lines { lines.append(line) }
    return lines
}

@Test func linesArriveWholeWhateverThePieces() {
    var splitter = LineSplitter()
    #expect(splitter.append(Data("Listen".utf8)).isEmpty)
    #expect(splitter.append(Data("ing for Jobs\r\nRunning job: build\nJob bu".utf8)) == ["Listening for Jobs", "Running job: build"])
    #expect(splitter.append(Data("ild completed".utf8)).isEmpty)
    #expect(splitter.finish() == ["Job build completed"])
    #expect(splitter.finish().isEmpty)
}

@Test(.timeLimit(.minutes(1))) func aLaunchedProcessStreamsItsOutputAndExitStatus() async throws {
    let process = try ProcessLauncher().launch(
        URL(fileURLWithPath: "/bin/sh"), ["-c", #"echo one; echo "two $HELMR_TEST_VALUE" >&2; printf three; exit 3"#],
        environment: ["HELMR_TEST_VALUE": "from the environment"])
    #expect(await collect(process) == ["one", "two from the environment", "three"])
    #expect(await process.exitCode() == 3)
}

@Test(.timeLimit(.minutes(1))) func detachingKillsOnlyTheProcess() async throws {
    let process = try ProcessLauncher().launch(URL(fileURLWithPath: "/bin/sleep"), ["30"], environment: [:])
    process.detach()
    #expect(await process.exitCode() == SIGKILL)
    process.detach() // a second detach of an ended process changes nothing
}

@Test func theFakeEngineBehavesLikeTheRealOnes() async throws {
    let engine = FakeContainerEngine()
    engine.images = ["img"]
    let spec = ContainerSpec(name: "c1", image: "img", labels: [ContainerLabels.runner: "r"],
                             environment: [:], cpus: 1, memoryGB: 1)
    let run = try await engine.run(spec)
    await #expect(throws: EngineError.command("container c1 is running")) { try await engine.delete("c1") }
    try await engine.stop("c1")
    #expect(await run.exitCode() == 143)
    try await engine.delete("c1")
    #expect(engine.all.isEmpty)

    _ = try await engine.run(ContainerSpec(name: "c2", image: "img", labels: [ContainerLabels.runner: "r"],
                                           environment: [:], cpus: 1, memoryGB: 1))
    let follow = try await engine.follow("c2")
    engine.exit("c2", code: 0)
    #expect(await follow.exitCode() == 0)
    #expect(try await engine.containers(labelled: "r").map(\.id) == ["c2"])
    #expect(try await engine.containers(labelled: "other").isEmpty)
    // A run the engine cannot serve exits at once and makes no container, as the real CLIs do.
    let noImage = try await engine.run(ContainerSpec(name: "c3", image: "missing", labels: [:], environment: [:],
                                                     cpus: 1, memoryGB: 1))
    #expect(await noImage.exitCode() == 125)
    engine.running = false
    let stopped = try await engine.run(spec)
    #expect(await stopped.exitCode() == 1)
    #expect(engine.all.map(\.id) == ["c2"])
}

@Test func engineErrorsNameTheEngine() {
    #expect(EngineError.notInstalled.explanation(.dockerDesktop) == "Docker Desktop is not installed on this Mac.")
    #expect(EngineError.notRunning("").explanation(.colima) == "Colima is not running.")
    #expect(EngineError.notRunning("socket refused").explanation(.dockerDesktop) == "Docker Desktop is not running: socket refused")
    #expect(EngineError.command("no space left").explanation(.appleContainer) == "Apple container refused: no space left")
}

@Test func aSpecOrJITConfigNeverPrintsTheCredential() {
    let secret = "c2VjcmV0LWppdC1jb25maWc"
    let spec = ContainerSpec(name: "c1", image: "img", labels: [ContainerLabels.runner: "r"],
                             environment: ["HELMR_JITCONFIG": secret], cpus: 2, memoryGB: 4)
    let jit = JITConfig(runnerID: 23, encoded: secret)
    for text in ["\(spec)", String(reflecting: spec), "\(jit)", String(reflecting: jit)] {
        #expect(!text.contains(secret))
    }
    #expect("\(spec)".contains("HELMR_JITCONFIG")) // names only
    #expect("\(spec)".contains("c1") && "\(jit)".contains("23"))
}

@Test func aDigestOrAnIDNamesNoImage() {
    #expect(ImageReference.short("docker.io/library/helmr-runner@sha256:f6863ad2f11f3750abf3e977803047c17dab50a56ecb98631633cf241e757747") == nil)
    #expect(ImageReference.short("helmr-runner:2.338.2-796cd0a9769d@sha256:f6863ad2") == nil)
    #expect(ImageReference.short("sha256:f6863ad2f11f") == nil)
    #expect(ImageReference.short("f6863ad2f11f") == nil)
    #expect(ImageReference.short("docker.io/library/alpine:3.20") == "alpine:3.20")
}
