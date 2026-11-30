import Foundation

public enum RegistrarError: Error, Equatable {
    /// The last lines `config.sh` printed, with the token removed.
    case configFailed(String)
}

public protocol Registering: Sendable {
    func configure(_ config: RunnerConfig, registrationToken: String) async throws
    /// Deletes the local registration so `config.sh` can run again. Keeps the runner itself.
    func clearLocalRegistration(_ config: RunnerConfig) throws
    func isConfigured(_ config: RunnerConfig) -> Bool
    /// The id GitHub gave the runner this folder registered (`agentId` in `.runner`), if any.
    func registeredAgentID(_ config: RunnerConfig) -> Int?
}

public struct Registrar: Registering {
    static let registrationFiles = [".runner", ".runner_migrated", ".credentials", ".credentials_rsaparams", ".service"]
    private let paths: HelmrPaths
    private let commands: any CommandRunning

    public init(paths: HelmrPaths, commands: any CommandRunning) {
        self.paths = paths
        self.commands = commands
    }

    public func configure(_ config: RunnerConfig, registrationToken: String) async throws {
        let root = paths.runnerRoot(config)
        var arguments = [
            "--unattended", "--url", config.repoURL.absoluteString, "--name", config.runnerName,
            "--work", "_work",
        ]
        // No --replace: a name GitHub already lists belongs to someone else, perhaps another Mac,
        // and config.sh must refuse it rather than take it over.
        if !config.labels.isEmpty {
            arguments += ["--labels", config.labels.joined(separator: ",")]
        }
        // config.sh reads any argument from ACTIONS_RUNNER_INPUT_<NAME>, so the token stays out of `ps`.
        let result = try await commands.run(
            root.appendingPathComponent("config.sh"), arguments,
            environment: ["ACTIONS_RUNNER_INPUT_TOKEN": registrationToken], cwd: root, timeout: 180)
        guard result.exitCode == 0 else {
            let output = (result.stdout + result.stderr)
                .replacingOccurrences(of: registrationToken, with: "[token]")
                .split(separator: "\n", omittingEmptySubsequences: true)
                .suffix(6).joined(separator: "\n")
            throw RegistrarError.configFailed(output)
        }
    }

    public func clearLocalRegistration(_ config: RunnerConfig) throws {
        let root = paths.runnerRoot(config)
        for name in Self.registrationFiles {
            let url = root.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    public func isConfigured(_ config: RunnerConfig) -> Bool {
        FileManager.default.fileExists(atPath: paths.runnerRoot(config).appendingPathComponent(".runner").path)
    }

    public func registeredAgentID(_ config: RunnerConfig) -> Int? {
        struct RunnerFile: Decodable { var agentId: Int }
        let url = paths.runnerRoot(config).appendingPathComponent(".runner")
        guard var data = try? Data(contentsOf: url) else { return nil }
        // config.sh writes the file as UTF-8 with a byte-order mark.
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { data.removeFirst(3) }
        return (try? JSONDecoder().decode(RunnerFile.self, from: data))?.agentId
    }
}
