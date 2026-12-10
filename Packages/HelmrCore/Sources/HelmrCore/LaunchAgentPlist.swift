import Foundation

/// Builds the runner's launch agent. Same keys as GitHub's template, minus `SessionCreate`
/// (it starts the runner in a session without the login keychain, which breaks code signing)
/// and minus `UserName` (ignored for per-user agents). The program is Helmr's signed launcher
/// when there is one (`RunnerLauncher`), and `AssociatedBundleIdentifiers` names Helmr: together
/// they make System Settings > Login Items list the agent under Helmr instead of as "runsvc.sh".
public enum LaunchAgentPlist {
    public struct NotAPropertyList: Error {}

    /// Helmr's bundle identifier, as `project.yml` sets it.
    public static let appBundleIdentifier = "app.helmr.Helmr"

    /// The launcher when there is one, else the runner's own runsvc.sh.
    public static func programArguments(config: RunnerConfig, paths: HelmrPaths, launcher: URL?) -> [String] {
        [launcher?.path ?? paths.runnerRoot(config).appendingPathComponent("runsvc.sh").path]
    }

    public static func data(config: RunnerConfig, paths: HelmrPaths, launcher: URL? = nil) throws -> Data {
        let root = paths.runnerRoot(config).path
        let logs = paths.logDir(config).path
        let plist: [String: Any] = [
            "Label": config.serviceLabel,
            "ProgramArguments": programArguments(config: config, paths: paths, launcher: launcher),
            "WorkingDirectory": root,
            "RunAtLoad": true,
            "ProcessType": "Interactive",
            "StandardOutPath": "\(logs)/stdout.log",
            "StandardErrorPath": "\(logs)/stderr.log",
            "EnvironmentVariables": ["ACTIONS_RUNNER_SVC": "1"],
            "AssociatedBundleIdentifiers": [appBundleIdentifier],
        ]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    private static func dictionary(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// The folder the agent runs in, or nil when the data is not a plist or has none.
    public static func workingDirectory(of data: Data) -> String? {
        dictionary(data)?["WorkingDirectory"] as? String
    }

    /// The folder the plist at `url` runs in, when that is not `runnerRoot`: the agent then
    /// belongs to something else, such as a runner `svc.sh` installed under the same label.
    /// nil when it runs in `runnerRoot`, names no folder, or no plist can be read there.
    public static func foreignFolder(at url: URL, runnerRoot: URL) -> String? {
        guard let data = try? Data(contentsOf: url), let folder = workingDirectory(of: data),
              folder != runnerRoot.path else { return nil }
        return folder
    }

    /// The agent's `ProgramArguments`, or nil when the data is not a plist or has none.
    public static func programArguments(of data: Data) -> [String]? {
        dictionary(data)?["ProgramArguments"] as? [String]
    }

    /// The same plist, starting `arguments` and naming Helmr. Every other key is kept.
    public static func settingProgram(_ data: Data, to arguments: [String]) throws -> Data {
        guard var plist = dictionary(data) else { throw NotAPropertyList() }
        plist["ProgramArguments"] = arguments
        plist["AssociatedBundleIdentifiers"] = [appBundleIdentifier]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    public static func hasSessionCreate(_ data: Data) -> Bool {
        dictionary(data)?["SessionCreate"] != nil
    }

    public static func removingSessionCreate(_ data: Data) throws -> Data {
        guard var plist = dictionary(data) else { throw NotAPropertyList() }
        plist.removeValue(forKey: "SessionCreate")
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }
}
