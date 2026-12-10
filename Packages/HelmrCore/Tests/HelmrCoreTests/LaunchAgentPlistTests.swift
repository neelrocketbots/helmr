import Foundation
import Testing
@testable import HelmrCore

private let config = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])
private let paths = HelmrPaths(home: URL(fileURLWithPath: "/Users/someone"))

private func dictionary(_ data: Data) throws -> [String: Any] {
    try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
}

@Test func plistMatchesTheOfficialTemplateWithoutSessionCreate() throws {
    let plist = try dictionary(LaunchAgentPlist.data(config: config, paths: paths))
    #expect(plist["Label"] as? String == "actions.runner.acme-widget.Mac-widget")
    #expect(plist["ProgramArguments"] as? [String] == ["/Users/someone/.helmr/acme-widget/runsvc.sh"])
    #expect(plist["WorkingDirectory"] as? String == "/Users/someone/.helmr/acme-widget")
    #expect(plist["RunAtLoad"] as? Bool == true)
    #expect(plist["ProcessType"] as? String == "Interactive")
    #expect(plist["StandardOutPath"] as? String
        == "/Users/someone/Library/Logs/actions.runner.acme-widget.Mac-widget/stdout.log")
    #expect(plist["StandardErrorPath"] as? String
        == "/Users/someone/Library/Logs/actions.runner.acme-widget.Mac-widget/stderr.log")
    #expect((plist["EnvironmentVariables"] as? [String: String]) == ["ACTIONS_RUNNER_SVC": "1"])
    #expect(plist["SessionCreate"] == nil)
    #expect(plist["UserName"] == nil)
}

@Test func plistNamesHelmrSoLoginItemsShowsItUnderHelmr() throws {
    let plist = try dictionary(LaunchAgentPlist.data(config: config, paths: paths))
    #expect(plist["AssociatedBundleIdentifiers"] as? [String] == ["app.helmr.Helmr"])
}

@Test func plistStartsTheLauncherWhenThereIsOne() throws {
    let launcher = URL(fileURLWithPath: "/Applications/Helmr.app/Contents/MacOS/helmr-launcher")
    let plist = try dictionary(LaunchAgentPlist.data(config: config, paths: paths, launcher: launcher))
    #expect(plist["ProgramArguments"] as? [String] == [launcher.path])
    // runsvc.sh still runs in the runner's folder: the launcher starts ./runsvc.sh.
    #expect(plist["WorkingDirectory"] as? String == "/Users/someone/.helmr/acme-widget")
}

@Test func findsAndStripsSessionCreate() throws {
    var plist = try dictionary(LaunchAgentPlist.data(config: config, paths: paths))
    plist["SessionCreate"] = true
    let tainted = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    #expect(LaunchAgentPlist.hasSessionCreate(tainted))

    let cleaned = try LaunchAgentPlist.removingSessionCreate(tainted)
    #expect(!LaunchAgentPlist.hasSessionCreate(cleaned))
    #expect(try dictionary(cleaned)["Label"] as? String == "actions.runner.acme-widget.Mac-widget")
}

@Test func unreadableDataHasNoSessionCreate() {
    #expect(!LaunchAgentPlist.hasSessionCreate(Data("not a plist".utf8)))
    #expect(throws: (any Error).self) {
        try LaunchAgentPlist.removingSessionCreate(Data("not a plist".utf8))
    }
}
