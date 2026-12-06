import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

/// Output of a build with BuildKit's plain progress, as `container build --progress plain` and
/// `docker build` with BuildKit print it (written from BuildKit's format, cut short).
private let plainBuild = [
    #"#0 building with "default" instance using docker driver"#,
    "#1 [internal] load build definition from Containerfile",
    "#1 transferring dockerfile: 1.21kB done",
    "#1 DONE 0.0s",
    "#2 [internal] load metadata for docker.io/library/ubuntu:24.04",
    "#2 DONE 1.2s",
    "#4 [1/7] FROM docker.io/library/ubuntu:24.04@sha256:66460d557b25769b102175144d538d88219c077c678a49af4afca6fbfc1b5252",
    "#4 CACHED",
    "#5 [2/7] RUN apt-get update     && apt-get install -y --no-install-recommends ca-certificates curl git jq",
    "#5 0.231 Get:1 http://ports.ubuntu.com/ubuntu-ports noble InRelease [256 kB]",
    "#5 3.456 [1/2] a step's own output that looks like a step",
    "#5 DONE 12.3s",
    "#6 [3/7] RUN useradd --create-home --shell /bin/bash runner",
    "#6 DONE 0.4s",
    "#9 exporting to image",
    "#9 exporting layers 2.1s done",
]

/// What `container build --progress plain` 1.7.1 printed for a small four-step Dockerfile on a
/// real Mac (the setup's workspace sample, apple-build-plain-sample.txt), unchanged. BuildKit
/// prints no line for a metadata step, so the last step it names is 3 of 4.
private let appleSample = #"""
#1 [resolver] fetching image...docker.io/library/alpine:3.20
#1 DONE 0.0s

#2 [internal] load build definition from Dockerfile
#2 transferring dockerfile: 2B done
#2 DONE 0.0s

#3 [internal] load .dockerignore
#3 transferring context: 2B done
#3 DONE 0.0s

#4 [internal] load build context
#4 transferring context: 29B done
#4 DONE 0.0s

#5 oci-layout://docker.io/library/alpine:3.20@sha256:d9e853e87e55526f6b2917df91a2115c36dd7c696a35be12163d44e6e2a4b6bc
#5 resolve docker.io/library/alpine:3.20@sha256:d9e853e87e55526f6b2917df91a2115c36dd7c696a35be12163d44e6e2a4b6bc
#5 resolve docker.io/library/alpine:3.20@sha256:d9e853e87e55526f6b2917df91a2115c36dd7c696a35be12163d44e6e2a4b6bc 0.2s done
#5 sha256:3f26bc2dec0b515f1c2818f6e13a8f1da1f88179a008445d4e587233386bff78 4.09MB / 4.09MB 0.1s done
#5 extracting sha256:3f26bc2dec0b515f1c2818f6e13a8f1da1f88179a008445d4e587233386bff78 0.1s done
#5 DONE 0.3s

#6 [linux/arm64 1/4] RUN echo one > /one
#6 DONE 0.1s

#7 [linux/arm64 2/4] RUN echo two > /two
#7 DONE 0.0s

#8 [linux/arm64 3/4] COPY f /f
#8 DONE 0.0s

#9 exporting to oci image format
#9 exporting layers 0.0s done
#9 exporting manifest sha256:86b3843e414bdc7bdb6fb475020baf08e82c2151e13f73b8cebb041b4e0ff14f done
#9 exporting config sha256:a047d94d8c031956cf64b2ffb41c21ee687a3c249aa13e224afa0a82ddaa1a0f done
#9 exporting manifest list sha256:13cc75928c5dcdaf5bd910bcfd852d7a6b5bff39d9c50e8d0fb9103d2e599ff8 done
#9 sending tarball 0.0s done
#9 DONE 0.1s
docker.io/library/helmr-sample:probe
"""#.components(separatedBy: "\n")

@Test func readsTheStepAndTotalFromBuildKitsPlainProgress() {
    #expect(BuildProgress.parse("#6 [3/7] RUN useradd --create-home --shell /bin/bash runner")
        == BuildProgress(step: 3, total: 7, label: "RUN useradd --create-home --shell /bin/bash runner"))
    // A stage with a name.
    #expect(BuildProgress.parse("#12 [stage-1 2/4] COPY --from=build /out /app")
        == BuildProgress(step: 2, total: 4, label: "COPY --from=build /out /app"))
    // A long instruction is cut short.
    let long = BuildProgress.parse(plainBuild[8])
    #expect(long?.step == 2 && long?.total == 7)
    #expect(long?.label.hasPrefix("RUN apt-get update && apt-get install") == true)
    #expect((long?.label.count ?? 0) <= 60)
}

@Test func readsTheLegacyDockerBuildersSteps() {
    #expect(BuildProgress.parse("Step 4/9 : WORKDIR /home/runner/actions-runner")
        == BuildProgress(step: 4, total: 9, label: "WORKDIR /home/runner/actions-runner"))
}

@Test func linesThatStartNoStepAreNotProgress() {
    for line in ["#4 CACHED", "#5 DONE 12.3s", "#1 [internal] load build definition from Containerfile",
                 "#5 0.231 Get:1 http://ports.ubuntu.com/ubuntu-ports noble InRelease [256 kB]",
                 "#5 3.456 [1/2] a step's own output that looks like a step",
                 " > [5/7] RUN curl -fsSL -o runner.tar.gz:", "#9 exporting layers 2.1s done", "", "Step x/7 : RUN",
                 "#3 [0/0] nothing", "#3 [5/3] more steps than there are",
                 "ERROR: failed to solve: process did not complete successfully: exit code: 22"] {
        #expect(BuildProgress.parse(line) == nil, "\(line)")
    }
}

@Test func theStepShownIsTheHighestSeen() {
    var tracker = BuildProgressTracker()
    let seen = plainBuild.prefix(14).compactMap { tracker.see($0) } // up to the export
    #expect(seen.map(\.step) == [1, 2, 3])
    // Stages built side by side: a lower step seen later changes nothing.
    #expect(tracker.see("#13 [stage-1 2/7] RUN make") == nil)
    #expect(tracker.highest?.step == 3)
    #expect(tracker.see("#14 [5/7] RUN curl") == BuildProgress(step: 5, total: 7, label: "RUN curl"))
}

@Test func progressReadsAsAStepOfTheTotal() {
    #expect(BuildProgress(step: 3, total: 5).summary == "step 3 of 5")
    #expect(BuildProgress(step: 3, total: 5).fraction == 0.6)
    #expect(BuildProgress(step: 1, total: 0).fraction == 0)
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [BuildProgress] = []
    func add(_ progress: BuildProgress) { lock.withLock { recorded.append(progress) } }
    var all: [BuildProgress] { lock.withLock { recorded } }
}

@Test(.timeLimit(.minutes(1))) func aBuildReportsEachStepAsItStarts() async throws {
    let attachment = FakeAttachment()
    for line in plainBuild { attachment.emit(line) }
    attachment.end(0)
    let seen = Seen()
    try await BuildStream.run(attachment, timeout: 60, what: "build", progress: seen.add)
    #expect(seen.all.map { $0.finishing ? "finishing" : $0.summary } == ["step 1 of 7", "step 2 of 7", "step 3 of 7", "finishing"])
}

@Test(.timeLimit(.minutes(1))) func aFailedBuildSaysTheEndOfItsOutput() async {
    let attachment = FakeAttachment()
    for line in plainBuild.prefix(9) { attachment.emit(line) }
    attachment.emit("#5 ERROR: process \"/bin/sh -c apt-get update\" did not complete successfully: exit code: 100")
    attachment.emit("")
    attachment.emit("ERROR: failed to solve: process \"/bin/sh -c apt-get update\" did not complete successfully: exit code: 100")
    attachment.end(1)
    await #expect(throws: EngineError.command(
        #"#5 ERROR: process "/bin/sh -c apt-get update" did not complete successfully: exit code: 100 "#
            + #"ERROR: failed to solve: process "/bin/sh -c apt-get update" did not complete successfully: exit code: 100"#)) {
        try await BuildStream.run(attachment, timeout: 60, what: "build", progress: { _ in })
    }

    let silent = FakeAttachment()
    silent.end(2)
    await #expect(throws: EngineError.command("exit code 2")) {
        try await BuildStream.run(silent, timeout: 60, what: "build", progress: { _ in })
    }
}

@Test func aFailuresDetailKeepsTheLastLineWhateverItsLength() {
    let long = String(repeating: "x", count: 300)
    let detail = BuildStream.detail(["earlier", long], code: 1)
    #expect(detail.count == 200 && detail.hasPrefix("xxx") && detail.hasSuffix("…"))
    #expect(BuildStream.detail(["one", "two", "three"], code: 1) == "one two three")
}

@Test(.timeLimit(.minutes(1))) func aBuildThatRunsPastItsTimeIsEnded() async {
    let attachment = FakeAttachment()
    attachment.emit(plainBuild[6])
    await #expect(throws: EngineError.timedOut("build --tag")) {
        try await BuildStream.run(attachment, timeout: 0.05, what: "build --tag", progress: { _ in })
    }
    #expect(attachment.detached)
}

@Test(.timeLimit(.minutes(1))) func appleContainerBuildsWithPlainProgressAndReportsIt() async throws {
    let launcher = FakeLauncher()
    launcher.play = { attachment in
        for line in plainBuild { attachment.emit(line) }
        attachment.end(0)
    }
    let commands = FakeCommands()
    let seen = Seen()
    try await AppleContainerEngine(commands: commands, launcher: launcher, fileExists: { _ in true }).buildImage(
        tag: "helmr-runner:2.338.2-0123456789ab", context: URL(fileURLWithPath: "/h/.helmr/_image"),
        arguments: ["RUNNER_VERSION": "2.338.2", "RUNNER_SHA256": "9f8e"], progress: seen.add)
    #expect(launcher.launches == [FakeLauncher.Launch(
        executable: "/usr/local/bin/container",
        arguments: ["build", "--progress", "plain", "--tag", "helmr-runner:2.338.2-0123456789ab",
                    "--file", "/h/.helmr/_image/Containerfile",
                    "--build-arg", "RUNNER_SHA256=9f8e", "--build-arg", "RUNNER_VERSION=2.338.2", "/h/.helmr/_image"],
        environment: [:])])
    #expect(commands.calls.isEmpty)
    #expect(seen.all.suffix(2) == [BuildProgress(step: 3, total: 7, label: "RUN useradd --create-home --shell /bin/bash runner"),
                                   .finishing(total: 7)])
}

@Test(.timeLimit(.minutes(1))) func appleContainerSaysWhyABuildFailed() async {
    let launcher = FakeLauncher()
    launcher.play = { $0.fail(1, saying: "Error: failed to read Containerfile") }
    await #expect(throws: EngineError.command("Error: failed to read Containerfile")) {
        try await AppleContainerEngine(commands: FakeCommands(), launcher: launcher, fileExists: { _ in true })
            .buildImage(tag: "t", context: URL(fileURLWithPath: "/ctx"), arguments: [:], progress: { _ in })
    }
}

/// Docker's legacy builder refuses `--progress`; BuildKit reads the variable instead, and the
/// legacy builder ignores it and prints `Step n/m` lines.
@Test(.timeLimit(.minutes(1))) func dockerBuildsInItsContextWithPlainProgressByVariable() async throws {
    let launcher = FakeLauncher()
    launcher.play = { attachment in
        attachment.emit("Step 1/7 : FROM ubuntu:24.04")
        attachment.emit(" ---> 3db8720ecbf5")
        attachment.emit("Step 2/7 : ARG RUNNER_VERSION")
        attachment.end(0)
    }
    let seen = Seen()
    let docker = DockerEngine(kind: .colima, context: "colima", docker: URL(fileURLWithPath: "/opt/homebrew/bin/docker"),
                              colima: nil, commands: FakeCommands(), launcher: launcher)
    try await docker.buildImage(tag: "t", context: URL(fileURLWithPath: "/ctx"), arguments: ["A": "1"], progress: seen.add)
    #expect(launcher.launches == [FakeLauncher.Launch(
        executable: "/opt/homebrew/bin/docker",
        arguments: ["--context", "colima", "build", "--tag", "t", "--file", "/ctx/Containerfile", "--build-arg", "A=1", "/ctx"],
        environment: ["BUILDKIT_PROGRESS": "plain"])])
    #expect(seen.all.map(\.summary) == ["step 1 of 7", "step 2 of 7"])
}

@Test(.timeLimit(.minutes(1))) func theFakeEngineReportsTheProgressItIsGiven() async throws {
    let engine = FakeContainerEngine()
    engine.buildProgress = [BuildProgress(step: 1, total: 5), BuildProgress(step: 3, total: 5)]
    let seen = Seen()
    try await engine.buildImage(tag: "t", context: URL(fileURLWithPath: "/ctx"), arguments: [:], progress: seen.add)
    #expect(seen.all.map(\.step) == [1, 3])
    #expect(engine.images.contains("t"))
}

@Test func readsTheRealAppleOutputThenFinishes() {
    var tracker = BuildProgressTracker()
    let seen = appleSample.compactMap { tracker.see($0) }
    #expect(seen == [
        BuildProgress(step: 1, total: 4, label: "RUN echo one > /one"),
        BuildProgress(step: 2, total: 4, label: "RUN echo two > /two"),
        BuildProgress(step: 3, total: 4, label: "COPY f /f"),
        BuildProgress.finishing(total: 4),
    ])
    #expect(seen.last?.fraction == 1)
}

@Test func anyTokensBeforeTheStepAreAPlatformOrAStage() {
    #expect(BuildProgress.parse("#6 [linux/arm64 1/4] RUN echo one > /one")
        == BuildProgress(step: 1, total: 4, label: "RUN echo one > /one"))
    #expect(BuildProgress.parse("#6 [linux/arm64 build 2/5] RUN make")
        == BuildProgress(step: 2, total: 5, label: "RUN make"))
}

@Test func theExportIsTheFinish() {
    for line in ["#9 exporting to oci image format", "#11 exporting to image", "#11 exporting to docker image format",
                 "Successfully built 3db8720ecbf5", "Successfully tagged helmr-runner:2.338.2-0123456789ab"] {
        #expect(BuildProgress.parse(line)?.finishing == true, "\(line)")
    }
    for line in ["#9 exporting layers 0.0s done", "#9 sending tarball 0.0s done", "#5 0.1 exporting to the world"] {
        #expect(BuildProgress.parse(line) == nil, "\(line)")
    }
    var tracker = BuildProgressTracker()
    _ = tracker.see("#5 [5/7] RUN curl")
    #expect(tracker.see("#11 exporting to image") == BuildProgress.finishing(total: 7))
    // Nothing after the finish counts, and a second finish is no news.
    #expect(tracker.see("#12 [6/7] RUN late") == nil)
    #expect(tracker.see("Successfully tagged x") == nil)
    #expect(BuildProgress.finishing(total: 7).isPast(BuildProgress(step: 7, total: 7)))
    #expect(!BuildProgress(step: 7, total: 7).isPast(BuildProgress.finishing(total: 7)))
}

@Test(.timeLimit(.minutes(1))) func theRealAppleOutputReportsEachStepThenTheFinish() async throws {
    let attachment = FakeAttachment()
    for line in appleSample { attachment.emit(line) }
    attachment.end(0)
    let seen = Seen()
    try await BuildStream.run(attachment, timeout: 60, what: "build", progress: seen.add)
    #expect(seen.all.map { $0.finishing ? "finishing" : $0.summary } == ["step 1 of 4", "step 2 of 4", "step 3 of 4", "finishing"])
}
