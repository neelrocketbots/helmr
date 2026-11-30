import Foundation
import Testing
@testable import HelmrCore

@Test func runsACommandAndCapturesOutput() async throws {
    let result = try await ProcessCommandRunner().run(
        URL(fileURLWithPath: "/bin/sh"), ["-c", "printf out; printf err >&2; exit 3"],
        environment: [:], cwd: nil, timeout: 10)
    #expect(result.exitCode == 3)
    #expect(result.stdout == "out")
    #expect(result.stderr == "err")
}

@Test func passesEnvironmentAndWorkingDirectory() async throws {
    let result = try await ProcessCommandRunner().run(
        URL(fileURLWithPath: "/bin/sh"), ["-c", "printf \"$HELMR_PROBE\"; pwd"],
        environment: ["HELMR_PROBE": "seen:"], cwd: URL(fileURLWithPath: "/usr"), timeout: 10)
    #expect(result.stdout == "seen:/usr\n")
}

@Test func stopsACommandThatRunsTooLong() async {
    await #expect(throws: CommandError.timedOut) {
        try await ProcessCommandRunner().run(
            URL(fileURLWithPath: "/bin/sleep"), ["30"], environment: [:], cwd: nil, timeout: 0.5)
    }
}

@Test func survivesOutputLargerThanAPipeBuffer() async throws {
    let result = try await ProcessCommandRunner().run(
        URL(fileURLWithPath: "/bin/sh"), ["-c", "head -c 300000 /dev/zero | tr '\\0' 'a'"],
        environment: [:], cwd: nil, timeout: 20)
    #expect(result.stdout.count == 300_000)
}
