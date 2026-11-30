import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

private let config = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])

private func tempHome() throws -> HelmrPaths {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-uninstall-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    return HelmrPaths(home: home)
}

/// A launchctl that says "not loaded" to every `print`.
private func notLoadedCommands() -> FakeCommands {
    let commands = FakeCommands()
    commands.respond = { call in
        call.arguments.first == "print" ? CommandResult(exitCode: 113) : CommandResult(exitCode: 0)
    }
    return commands
}

@Test func readsTheWorkingDirectoryOfAPlist() throws {
    let paths = HelmrPaths(home: URL(fileURLWithPath: "/Users/someone"))
    let data = try LaunchAgentPlist.data(config: config, paths: paths)
    #expect(LaunchAgentPlist.workingDirectory(of: data) == "/Users/someone/.helmr/acme-widget")
    #expect(LaunchAgentPlist.workingDirectory(of: Data("junk".utf8)) == nil)
}

@Test func uninstallRefusesAPlistThatIsNotHelmrs() async throws {
    let paths = try tempHome()
    defer { try? FileManager.default.removeItem(at: paths.home) }
    let plistURL = paths.plistURL(config)
    try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    // The same label, installed by `svc.sh` for a runner in another folder.
    let foreign: [String: Any] = ["Label": config.serviceLabel, "WorkingDirectory": "/Users/someone/actions-runner"]
    try PropertyListSerialization.data(fromPropertyList: foreign, format: .xml, options: 0).write(to: plistURL)

    let commands = FakeCommands()
    let service = LaunchAgentService(paths: paths, commands: commands, uid: 501)
    await #expect(throws: ServiceError.notHelmrs("/Users/someone/actions-runner")) { try await service.uninstall(config) }
    #expect(FileManager.default.fileExists(atPath: plistURL.path)) // left alone
    #expect(commands.calls.isEmpty) // nothing was asked of launchctl, so nothing was booted out
}

/// Only a plist that names another folder is refused. A damaged one is most likely Helmr's own,
/// and refusing it would leave Helmr unable to stop or remove its runner.
@Test func uninstallRemovesAPlistThatNamesNoFolder() async throws {
    let paths = try tempHome()
    defer { try? FileManager.default.removeItem(at: paths.home) }
    let plistURL = paths.plistURL(config)
    try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let service = LaunchAgentService(paths: paths, commands: notLoadedCommands(), uid: 501)

    try Data("junk".utf8).write(to: plistURL) // not a property list
    try await service.uninstall(config)
    #expect(!FileManager.default.fileExists(atPath: plistURL.path))

    let folderless: [String: Any] = ["Label": config.serviceLabel]
    try PropertyListSerialization.data(fromPropertyList: folderless, format: .xml, options: 0).write(to: plistURL)
    try await service.uninstall(config)
    #expect(!FileManager.default.fileExists(atPath: plistURL.path))
}

@Test func uninstallRemovesHelmrsOwnPlist() async throws {
    let paths = try tempHome()
    defer { try? FileManager.default.removeItem(at: paths.home) }
    let service = LaunchAgentService(paths: paths, commands: notLoadedCommands(), uid: 501)
    try service.install(config)
    try await service.uninstall(config)
    #expect(!service.isInstalled(config))
}

@Test func uninstallingTwiceAtOnceDoesNotFail() async throws {
    let paths = try tempHome()
    defer { try? FileManager.default.removeItem(at: paths.home) }
    let service = LaunchAgentService(paths: paths, commands: notLoadedCommands(), uid: 501)
    try service.install(config)
    async let first: Void = service.uninstall(config)
    async let second: Void = service.uninstall(config)
    _ = try await (first, second)
    try await service.uninstall(config) // and again with nothing there
    #expect(!service.isInstalled(config))
}

@Test func aRefusedUninstallIsWordedAsHelmrs() {
    #expect(ServiceError.notHelmrsMessage("/Users/someone/actions-runner")
        == "Helmr left a launch agent alone because it belongs to another folder: /Users/someone/actions-runner.")
}

/// `svc.sh install` writes `SessionCreate`, and so may another tool under the same label. Helmr
/// removes the key only from a plist that runs in this runner's folder.
@Test func repairSessionCreateRefusesAPlistThatIsNotHelmrs() throws {
    let paths = try tempHome()
    defer { try? FileManager.default.removeItem(at: paths.home) }
    let plistURL = paths.plistURL(config)
    try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let foreign: [String: Any] = ["Label": config.serviceLabel, "WorkingDirectory": "/Users/someone/actions-runner",
                                  "SessionCreate": true]
    let data = try PropertyListSerialization.data(fromPropertyList: foreign, format: .xml, options: 0)
    try data.write(to: plistURL)

    let commands = FakeCommands()
    let service = LaunchAgentService(paths: paths, commands: commands, uid: 501)
    #expect(throws: ServiceError.notHelmrs("/Users/someone/actions-runner")) { try service.repairSessionCreate(config) }
    #expect(try Data(contentsOf: plistURL) == data) // left alone
    #expect(commands.calls.isEmpty)
}

@Test func repairSessionCreateFixesHelmrsOwnPlist() throws {
    let paths = try tempHome()
    defer { try? FileManager.default.removeItem(at: paths.home) }
    let service = LaunchAgentService(paths: paths, commands: notLoadedCommands(), uid: 501)
    try service.install(config)
    let plistURL = paths.plistURL(config)
    var plist = try #require(PropertyListSerialization.propertyList(
        from: Data(contentsOf: plistURL), format: nil) as? [String: Any])
    plist["SessionCreate"] = true
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: plistURL)

    #expect(try service.repairSessionCreate(config))
    #expect(!LaunchAgentPlist.hasSessionCreate(try Data(contentsOf: plistURL)))
    #expect(try service.repairSessionCreate(config) == false) // nothing left to remove
}
