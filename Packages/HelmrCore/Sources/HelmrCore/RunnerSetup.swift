import Foundation

/// Takes one repository from nothing to a runner GitHub can see.
///
/// It never takes over anything Helmr did not make: before it changes anything it refuses when
/// the launch agent, the runner folder's registration or the runner name is already in use. A
/// setup that fails or is cancelled after registering undoes all of it, so Retry can start clean,
/// and says what it could not undo.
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
        /// GitHub never listed the runner online. Holds the last error GitHub answered with while
        /// setup waited, if any.
        case notSeenByGitHub(GitHubError?)
        /// Setup failed, or was cancelled, after it registered, and could not undo all of it.
        /// Holds the original reason's explanation and what was left behind.
        case incompleteCleanup(original: String, leftover: String)
        /// Setup failed, or was cancelled, before this folder recorded a registration, yet GitHub
        /// now lists a runner with the name, which was free when setup began. Helmr cannot prove
        /// that runner is this Mac's, so it is left alone. Holds the original reason's
        /// explanation and the runner name.
        case nameNowListed(original: String, runnerName: String)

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
            case .notSeenByGitHub(nil):
                "The runner started, but GitHub did not report it online within a minute. Check the network, then try again."
            case .notSeenByGitHub(let error?):
                "The runner started, but GitHub did not report it online within a minute. The last error while waiting: \(RunnerSetup.clause(error.explanation)). Check the network, then try again."
            case .incompleteCleanup(let original, let leftover):
                "\(RunnerSetup.sentence(original)) Helmr could not undo everything: \(leftover)."
            case .nameNowListed(let original, let name):
                "\(RunnerSetup.sentence(original)) GitHub now lists a runner named \(name). If it is this Mac’s, remove it in the repository’s runner settings."
            }
        }
    }

    /// The original reason an `incompleteCleanup` gives when the user cancelled.
    public static let cancelledExplanation = "Setup was cancelled."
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
            // config.sh may have registered before it failed. No agent was installed yet.
            let failure: any Error = error is CancellationError ? error : Failure.register(Self.detail(error))
            throw await undone(failure, config, agentInstalled: false)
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
            throw await undone(error, config, agentInstalled: true)
        }
    }

    /// Throws `CancellationError` when the user cancels while it waits.
    private func waitUntilGitHubSeesIt(_ config: RunnerConfig) async throws {
        var lastError: GitHubError?
        for attempt in 0..<Self.confirmTries {
            if attempt > 0 { await pause(Self.confirmPause) }
            try Task.checkCancellation()
            do {
                if let runner = try await github.runner(named: config.runnerName), runner.isOnline { return }
            } catch let error as GitHubError {
                lastError = error
            }
        }
        // A cancel during the last lookup reaches here as a transport error. It is still a cancel.
        try Task.checkCancellation()
        throw Failure.notSeenByGitHub(lastError)
    }

    /// Undoes the setup, then gives the error to throw: the original one when everything was
    /// undone, `nameNowListed` when GitHub lists a runner with the name that Helmr cannot prove is
    /// its own, and `incompleteCleanup` naming anything else that is left.
    private func undone(_ error: any Error, _ config: RunnerConfig, agentInstalled: Bool) async -> any Error {
        let undo = await undoRegistration(config, agentInstalled: agentInstalled)
        guard !undo.leftover.isEmpty || undo.nameListed else { return error }
        var original = switch error {
        case let failure as Failure: failure.explanation
        case is CancellationError: Self.cancelledExplanation
        default: error.localizedDescription
        }
        if undo.nameListed {
            let listed = Failure.nameNowListed(original: original, runnerName: config.runnerName)
            guard !undo.leftover.isEmpty else { return listed }
            original = listed.explanation
        }
        return Failure.incompleteCleanup(original: original, leftover: undo.leftover.joined(separator: "; "))
    }

    /// Undoes a setup that failed or was cancelled after it registered: unloads the agent and
    /// deletes its plist (launchd would load it at the next login), deletes the runner on GitHub
    /// and the local registration. Runs in its own task, so a cancelled setup still cleans up.
    /// Returns what it could not undo, one phrase each, and whether GitHub lists a runner with
    /// the name that this folder has no record of registering.
    ///
    /// On GitHub it deletes only the runner this folder registered: the one GitHub lists under
    /// the name whose id is the `agentId` in `.runner`. Another Mac may have taken the name since
    /// setup checked it, and that runner is not Helmr's to delete. With no `agentId` (config.sh
    /// may register on GitHub and then fail before it writes `.runner`), nothing is deleted, but
    /// a runner GitHub now lists under the name, which was free when setup began, is reported.
    private func undoRegistration(_ config: RunnerConfig, agentInstalled: Bool) async
        -> (leftover: [String], nameListed: Bool) {
        let folder = paths.runnerRoot(config).path
        return await Task { [service, github, registrar] in
            var leftover: [String] = []
            var nameListed = false
            if agentInstalled {
                do {
                    try await service.uninstall(config)
                } catch {
                    leftover.append("the launch agent \(config.serviceLabel) could not be removed (\(Self.clause(error)))")
                }
            }
            if let agentID = registrar.registeredAgentID(config) {
                do {
                    if let runner = try await github.runner(named: config.runnerName), runner.id == agentID {
                        do {
                            try await github.deleteRunner(id: runner.id)
                        } catch {
                            leftover.append("GitHub still lists the runner \(config.runnerName) (\(Self.clause(error)))")
                        }
                    }
                } catch {
                    leftover.append("GitHub may still list the runner \(config.runnerName) (\(Self.clause(error)))")
                }
            } else {
                // If GitHub cannot be asked, nothing is known to be left: config.sh most likely
                // failed for the same reason before it registered.
                nameListed = (try? await github.runner(named: config.runnerName)) != nil
            }
            do {
                try registrar.clearLocalRegistration(config)
            } catch {
                leftover.append("the registration in \(folder) could not be deleted (\(Self.clause(error)))")
            }
            return (leftover, nameListed)
        }.value
    }

    /// An error as a clause inside a sentence, without a closing full stop.
    private static func clause(_ error: any Error) -> String {
        clause((error as? GitHubError)?.explanation ?? detail(error))
    }

    private static func clause(_ text: String) -> String {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// Text that ends a sentence, so another can follow: a full stop is added when it has no mark.
    private static func sentence(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = text.last, !".!?".contains(last) else { return text }
        return text + "."
    }

    private static func detail(_ error: any Error) -> String {
        switch error {
        case RegistrarError.configFailed(let output): output
        case ServiceError.launchctl(let text): text
        case ServiceError.notHelmrs(let folder): ServiceError.notHelmrsMessage(folder)
        case InstallError.checksumMismatch: "the download did not match the checksum GitHub published."
        case InstallError.extractFailed(let text): text
        case InstallError.incompleteArchive: "the download did not contain the runner."
        default: error.localizedDescription
        }
    }
}
