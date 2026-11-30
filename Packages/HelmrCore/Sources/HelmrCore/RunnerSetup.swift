import Foundation

/// Takes one repository from nothing to a runner GitHub can see.
public struct RunnerSetup: Sendable {
    public enum Step: Int, Sendable, CaseIterable {
        case checking, installing, registering, starting, confirming
    }

    public enum Failure: Error, Equatable {
        case invalidRunnerName
        case publicRepository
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

        progress(.installing)
        let release = try await asking { try await github.latestRunnerRelease() }
        do {
            try await installer.install(release, into: paths.runnerRoot(config))
        } catch {
            throw Failure.install(Self.detail(error))
        }

        progress(.registering)
        let token = try await asking { try await github.registrationToken() }
        do {
            if registrar.isConfigured(config) { try registrar.clearLocalRegistration(config) }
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
            await undoStart(config)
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

    /// A failed or cancelled setup leaves nothing loaded and no plist, which launchd would load
    /// at the next login. Runs in its own task, so a cancelled setup still cleans up.
    private func undoStart(_ config: RunnerConfig) async {
        await Task { [service] in try? await service.uninstall(config) }.value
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
