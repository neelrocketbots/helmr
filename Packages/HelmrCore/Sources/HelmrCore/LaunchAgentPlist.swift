import Foundation

/// Builds the runner's launch agent. Same keys as GitHub's template, minus `SessionCreate`
/// (it starts the runner in a session without the login keychain, which breaks code signing)
/// and minus `UserName` (ignored for per-user agents).
public enum LaunchAgentPlist {
    public struct NotAPropertyList: Error {}

    public static func data(config: RunnerConfig, paths: HelmrPaths) throws -> Data {
        let root = paths.runnerRoot(config).path
        let logs = paths.logDir(config).path
        let plist: [String: Any] = [
            "Label": config.serviceLabel,
            "ProgramArguments": ["\(root)/runsvc.sh"],
            "WorkingDirectory": root,
            "RunAtLoad": true,
            "ProcessType": "Interactive",
            "StandardOutPath": "\(logs)/stdout.log",
            "StandardErrorPath": "\(logs)/stderr.log",
            "EnvironmentVariables": ["ACTIONS_RUNNER_SVC": "1"],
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

    public static func hasSessionCreate(_ data: Data) -> Bool {
        dictionary(data)?["SessionCreate"] != nil
    }

    public static func removingSessionCreate(_ data: Data) throws -> Data {
        guard var plist = dictionary(data) else { throw NotAPropertyList() }
        plist.removeValue(forKey: "SessionCreate")
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }
}
