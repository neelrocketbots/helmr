import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

private let config = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget", "fast"])

@Test func configuresWithTheTokenInTheEnvironmentOnly() async throws {
    let commands = FakeCommands()
    let paths = HelmrPaths(home: URL(fileURLWithPath: "/Users/someone"))
    try await Registrar(paths: paths, commands: commands).configure(config, registrationToken: "REG-TOKEN")

    let call = try #require(commands.calls.first)
    #expect(call.executable == "/Users/someone/.helmr/acme-widget/config.sh")
    #expect(call.cwd == "/Users/someone/.helmr/acme-widget")
    #expect(call.arguments == [
        "--unattended", "--url", "https://github.com/acme/widget", "--name", "Mac-widget",
        "--work", "_work", "--labels", "widget,fast",
    ])
    #expect(!call.arguments.contains("--replace")) // never takes over a runner another Mac registered
    #expect(call.environment == ["ACTIONS_RUNNER_INPUT_TOKEN": "REG-TOKEN"])
    #expect(!call.arguments.contains { $0.contains("REG-TOKEN") })
}

@Test func omitsLabelsWhenThereAreNone() async throws {
    let commands = FakeCommands()
    var bare = config
    bare.labels = []
    try await Registrar(paths: HelmrPaths(home: URL(fileURLWithPath: "/h")), commands: commands)
        .configure(bare, registrationToken: "T")
    #expect(!commands.calls[0].arguments.contains("--labels"))
}

@Test func aFailedConfigReportsTheLastOutputWithoutTheToken() async {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 1, stdout: "line one\nHttp response code: NotFound from 'POST https://api.github.com/actions/runner-registration' REG-TOKEN\n", stderr: "")
    await #expect(throws: RegistrarError.configFailed(
        "line one\nHttp response code: NotFound from 'POST https://api.github.com/actions/runner-registration' [token]")) {
        try await Registrar(paths: HelmrPaths(home: URL(fileURLWithPath: "/h")), commands: commands)
            .configure(config, registrationToken: "REG-TOKEN")
    }
}

@Test func clearsOnlyTheRegistrationFiles() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-reg-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    let paths = HelmrPaths(home: home)
    let root = paths.runnerRoot(config)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for name in [".runner", ".credentials", ".credentials_rsaparams", "config.sh"] {
        try "x".write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    let registrar = Registrar(paths: paths, commands: FakeCommands())
    #expect(registrar.isConfigured(config))

    try registrar.clearLocalRegistration(config)
    #expect(!registrar.isConfigured(config))
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".credentials").path))
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("config.sh").path))
    try registrar.clearLocalRegistration(config) // nothing left: still not an error
}

@Test func readsTheAgentIDTheRunnerFileRecords() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-reg-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    let paths = HelmrPaths(home: home)
    let root = paths.runnerRoot(config)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let registrar = Registrar(paths: paths, commands: FakeCommands())
    let file = root.appendingPathComponent(".runner")
    #expect(registrar.registeredAgentID(config) == nil) // no registration

    // config.sh writes it as UTF-8 with a byte-order mark.
    let json = #"{"agentId": 42, "agentName": "Mac-widget", "poolId": 1, "workFolder": "_work"}"#
    try (Data([0xEF, 0xBB, 0xBF]) + Data(json.utf8)).write(to: file)
    #expect(registrar.registeredAgentID(config) == 42)

    try Data(json.utf8).write(to: file)
    #expect(registrar.registeredAgentID(config) == 42)

    try Data("{}".utf8).write(to: file)
    #expect(registrar.registeredAgentID(config) == nil)
    try Data("not json".utf8).write(to: file)
    #expect(registrar.registeredAgentID(config) == nil)
}
