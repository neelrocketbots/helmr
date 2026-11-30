import Foundation
import Testing
@testable import HelmrCore

@Test func parsesLaunchctlPrint() {
    let running = """
    gui/502/actions.runner.acme-widget.Mac-widget = {
    \tactive count = 1
    \tstate = running
    \tprogram = /Users/someone/.helmr/acme-widget/runsvc.sh
    \tpid = 4242
    \tlast exit code = (never exited)
    }
    """
    #expect(LaunchAgentService.parsePrint(running) == ServiceStatus(loaded: true, pid: 4242, lastExitCode: nil))

    let exited = "x = {\n\tstate = not running\n\tlast exit code = 3\n}\n"
    #expect(LaunchAgentService.parsePrint(exited) == ServiceStatus(loaded: true, pid: nil, lastExitCode: 3))
}

/// Starts and stops a throwaway `sleep` service under a temporary home. Never a real runner.
@Test(.enabled(if: ProcessInfo.processInfo.environment["HELMR_LAUNCHD_TESTS"] == "1"))
func loadsRepairsAndUnloadsARealAgent() async throws {
    let id = UUID().uuidString.prefix(8).lowercased()
    let home = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/helmr-tests/\(id)")
    defer { try? FileManager.default.removeItem(at: home) }
    let paths = HelmrPaths(home: home)
    let config = RunnerConfig(owner: "helmr-test", repo: String(id), runnerName: "probe", labels: [])
    let root = paths.runnerRoot(config)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let script = root.appendingPathComponent("runsvc.sh")
    try "#!/bin/sh\nexec /bin/sleep 300\n".write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

    let service = LaunchAgentService(paths: paths, commands: ProcessCommandRunner(), uid: getuid())
    try service.install(config)
    #expect(try service.repairSessionCreate(config) == false)

    try await service.load(config)
    let loaded = await service.status(config)
    #expect(loaded.loaded)
    #expect(loaded.pid != nil)
    try await service.load(config) // loading twice is not an error

    // Someone ran `svc.sh install`: the key is back.
    let plistURL = paths.plistURL(config)
    var plist = try #require(PropertyListSerialization.propertyList(
        from: Data(contentsOf: plistURL), format: nil) as? [String: Any])
    plist["SessionCreate"] = true
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: plistURL)
    #expect(try service.repairSessionCreate(config) == true)
    #expect(!LaunchAgentPlist.hasSessionCreate(try Data(contentsOf: plistURL)))

    try await service.unload(config)
    #expect(await service.status(config) == ServiceStatus(loaded: false, pid: nil, lastExitCode: nil))
    try await service.unload(config) // unloading twice is not an error

    try await service.uninstall(config)
    #expect(!FileManager.default.fileExists(atPath: plistURL.path))
}
