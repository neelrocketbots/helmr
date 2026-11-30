import Foundation

/// Takes one repository from nothing to a runner GitHub can see.
///
/// It never takes over anything Helmr did not make: before it changes anything it refuses when
/// the launch agent, the runner folder's registration or the runner name is already in use. A
/// setup that fails or is cancelled after registering undoes all of it, so Retry can start clean.
public struct RunnerSetup: Sendable {
    public enum Step: Int, Sendable, CaseIterable {
        case checking, installing, registering, starting, confirming
    }

    public enum Failure: Error, Equatable {
        case invalidRunnerName
        case publicRepository
        /// A launch agent with this label is on disk or loaded. Holds the label.
        case launchAgentExists(String)
        /// The runner folder already holds a registration. Holds the folder's path.
        case folderInUse(String)
        /// GitHub already lists a runner with this name for the repository. Holds the name.
        case runnerNameTaken(String)
        case github(GitHubError)
        case install(String)
        case register(String)
        case start(String)
        case notSeenByGitHub

        /// One or two plain sentences for the setup window.
        public var explanation: String {
            switch self {
            case .invalidRunnerName:
                "The runner name may only use letters, digits, hyphens, underscores and full stops, up to 64 characters."
            case .publicRepository:
                "This repository is public. A pull request from a fork could run any code on this Mac, so Helmr only sets up runners for private repositories."
            case .launchAgentExists(let label):
                "A launch agent named \(label) already exists on this Mac, so another runner may use this name. Helmr will not take it over: remove that runner first, or choose a different runner name under Advanced."
            case .folderInUse(let path):
                "The folder \(path) already holds a registered runner, perhaps one Helmr set up for a repository with a similar name. Remove that runner in Helmr, or delete the folder if nothing uses it, then try again."
            case .runnerNameTaken(let name):
                "GitHub already lists a runner named \(name) for this repository, perhaps on another Mac. Choose a different runner name under Advanced, or remove the old runner in the repository’s Settings under Actions, Runners, then try again."
            case .github(let error):
                error.explanation
            case .install(let detail):
                "The runner could not be downloaded or unpacked: \(detail)"
            case .register(let detail):
                "GitHub did not accept the registration: \(detail)"
            case .start(let detail):
                "macOS did not start the runner service: \(detail)"
            case .notSeenByGitHub:
                "The runner started, but GitHub did not report it online within a minute. Check the network, then try again."
            }
        }
    }

    public static let confirmTries = 12
    public static let confirmPause: TimeInterval = 5

    private let paths: HelmrPaths
    private let github: any GitHubAPI
    private let installer: any RunnerInstalling
    private let registrar: any Registering
    private let service: any ServiceControlling
    private let pause: @Sendable (TimeInterval) async -> Void

    public init(paths: HelmrPaths, github: any GitHubAPI, installer: any RunnerInstalling,
                registrar: any Registering, service: any ServiceControlling,
                pause: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.paths = paths
        self.github = github
        self.installer = installer
        self.registrar = registrar
        self.service = service
        self.pause = pause
    }

    private func asking<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as GitHubError {
            throw Failure.github(error)
        }
    }

    public func run(_ config: RunnerConfig, progress: @escaping @Sendable (Step) -> Void) async throws {
        progress(.checking)
        guard RunnerConfig.isValidRunnerName(config.runnerName) else { throw Failure.invalidRunnerName }
        guard try await asking({ try await github.repoInfo() }).isPrivate else { throw Failure.publicRepository }
        let loaded = await service.status(config).loaded
        guard !loaded, !service.isInstalled(config) else { throw Failure.launchAgentExists(config.serviceLabel) }
        guard !registrar.isConfigured(config) else { throw Failure.folderInUse(paths.runnerRoot(config).path) }
        guard try await asking({ try await github.runner(named: config.runnerName) }) == nil else {
            throw Failure.runnerNameTaken(config.runnerName)
        }

        progress(.installing)
        let release = try await asking { try await github.latestRunnerRelease() }
        do {
            try await installer.install(release, into: paths.runnerRoot(config))
        } catch {
            throw Failure.install(Self.detail(error))
        }
        RunnerVersionReader.record(release.version, root: paths.runnerRoot(config))

        progress(.registering)
        let token = try await asking { try await github.registrationToken() }
        do {
            try await registrar.configure(config, registrationToken: token)
        } catch {
            throw Failure.register(Self.detail(error))
        }

        do {
            try Task.checkCancellation()
            progress(.starting)
            do {
                try service.install(config)
                try await service.load(config)
            } catch {
                throw Failure.start(Self.detail(error))
            }
            progress(.confirming)
            try await waitUntilGitHubSeesIt(config)
        } catch {
            await undoRegistration(config)
            throw error
        }
    }

    /// Throws `CancellationError` when the user cancels while it waits.
    private func waitUntilGitHubSeesIt(_ config: RunnerConfig) async throws {
        for attempt in 0..<Self.confirmTries {
            if attempt > 0 { await pause(Self.confirmPause) }
            try Task.checkCancellation()
            if let runner = try? await github.runner(named: config.runnerName), runner.isOnline { return }
        }
        throw Failure.notSeenByGitHub
    }

    /// Undoes a setup that failed or was cancelled after it registered: unloads the agent and
    /// deletes its plist (launchd would load it at the next login), deletes the registration on
    /// GitHub (none had this name before setup) and the local one. Runs in its own task, so a
    /// cancelled setup still cleans up.
    private func undoRegistration(_ config: RunnerConfig) async {
        await Task { [service, github, registrar] in
            try? await service.uninstall(config)
            if let runner = try? await github.runner(named: config.runnerName) {
                try? await github.deleteRunner(id: runner.id)
            }
            try? registrar.clearLocalRegistration(config)
        }.value
    }

    private static func detail(_ error: any Error) -> String {
        switch error {
        case RegistrarError.configFailed(let output): output
        case ServiceError.launchctl(let text): text
        case InstallError.checksumMismatch: "the download did not match the checksum GitHub published."
        case InstallError.extractFailed(let text): text
        case InstallError.incompleteArchive: "the download did not contain the runner."
        default: error.localizedDescription
        }
    }
}
