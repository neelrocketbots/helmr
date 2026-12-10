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
@Test func repairPlistRefusesAPlistThatIsNotHelmrs() throws {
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
    #expect(throws: ServiceError.notHelmrs("/Users/someone/actions-runner")) { try service.repairPlist(config) }
    #expect(try Data(contentsOf: plistURL) == data) // left alone
    #expect(commands.calls.isEmpty)
}

@Test func repairPlistRemovesSessionCreateFromHelmrsOwnPlist() throws {
    let paths = try tempHome()
    defer { try? FileManager.default.removeItem(at: paths.home) }
    let service = LaunchAgentService(paths: paths, commands: notLoadedCommands(), uid: 501)
    try service.install(config)
    let plistURL = paths.plistURL(config)
    var plist = try #require(PropertyListSerialization.propertyList(
        from: Data(contentsOf: plistURL), format: nil) as? [String: Any])
    plist["SessionCreate"] = true
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: plistURL)

    #expect(try service.repairPlist(config) == .sessionCreate)
    #expect(!LaunchAgentPlist.hasSessionCreate(try Data(contentsOf: plistURL)))
    #expect(try service.repairPlist(config).isEmpty) // nothing left to remove
}

/// An executable at `url`, standing in for Helmr's launcher.
private func makeLauncher(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "#!/bin/sh\n".write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
}

private func plist(_ url: URL) throws -> [String: Any] {
    try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
}

/// A runner set up before the launcher existed starts runsvc.sh directly; Helmr moves it to the
/// launcher, keeping the rest of the plist.
@Test func repairPlistPointsAnOlderPlistAtTheLauncher() throws {
    let paths = try tempHome()
    defer { try? FileManager.default.removeItem(at: paths.home) }
    try LaunchAgentService(paths: paths, commands: notLoadedCommands(), uid: 501).install(config)
    let plistURL = paths.plistURL(config)
    var old = try plist(plistURL)
    old.removeValue(forKey: "AssociatedBundleIdentifiers")
    old["SessionCreate"] = true
    try PropertyListSerialization.data(fromPropertyList: old, format: .xml, options: 0).write(to: plistURL)

    let launcher = paths.home.appendingPathComponent("Applications/Helmr.app/Contents/MacOS/helmr-launcher")
    try makeLauncher(launcher)
    let service = LaunchAgentService(paths: paths, commands: notLoadedCommands(), uid: 501, launcher: launcher)
    #expect(try service.repairPlist(config) == [.sessionCreate, .program])
    let repaired = try plist(plistURL)
    #expect(repaired["ProgramArguments"] as? [String] == [launcher.path])
    #expect(repaired["AssociatedBundleIdentifiers"] as? [String] == ["app.helmr.Helmr"])
    #expect(repaired["WorkingDirectory"] as? String == paths.runnerRoot(config).path)
    #expect(repaired["SessionCreate"] == nil)
    #expect(try service.repairPlist(config).isEmpty)
}

/// A development build has no launcher. It leaves a plist naming the installed Helmr's launcher
/// alone, so the two do not keep reloading the runner, but repairs one whose launcher is gone.
@Test func repairPlistWithoutALauncherKeepsAnotherLauncherUnlessItIsGone() throws {
    let paths = try tempHome()
    defer { try? FileManager.default.removeItem(at: paths.home) }
    let launcher = paths.home.appendingPathComponent("Applications/Helmr.app/Contents/MacOS/helmr-launcher")
    try makeLauncher(launcher)
    try LaunchAgentService(paths: paths, commands: notLoadedCommands(), uid: 501, launcher: launcher).install(config)

    let development = LaunchAgentService(paths: paths, commands: notLoadedCommands(), uid: 501)
    #expect(try development.repairPlist(config).isEmpty)
    #expect(try plist(paths.plistURL(config))["ProgramArguments"] as? [String] == [launcher.path])

    try FileManager.default.removeItem(at: launcher) // Helmr was deleted
    #expect(try development.repairPlist(config) == .program)
    #expect(try plist(paths.plistURL(config))["ProgramArguments"] as? [String]
        == [paths.runnerRoot(config).appendingPathComponent("runsvc.sh").path])
}

@Test func launcherIsUsedOnlyFromApplications() throws {
    let paths = try tempHome()
    defer { try? FileManager.default.removeItem(at: paths.home) }
    let home = paths.home
    let inApplications = home.appendingPathComponent("Applications/Helmr.app")
    try makeLauncher(inApplications.appendingPathComponent("Contents/MacOS/helmr-launcher"))
    #expect(RunnerLauncher.locate(bundle: inApplications, home: home)
        == inApplications.appendingPathComponent("Contents/MacOS/helmr-launcher"))

    let elsewhere = home.appendingPathComponent("Downloads/Helmr.app")
    try makeLauncher(elsewhere.appendingPathComponent("Contents/MacOS/helmr-launcher"))
    #expect(RunnerLauncher.locate(bundle: elsewhere, home: home) == nil)

    let noLauncher = home.appendingPathComponent("Applications/Other.app")
    try FileManager.default.createDirectory(at: noLauncher, withIntermediateDirectories: true)
    #expect(RunnerLauncher.locate(bundle: noLauncher, home: home) == nil)
}
