import Foundation

/// Sets up an isolated runner: checks the repository and the engine, starts the engine, builds
/// the image, then hands the runner to the fleet, whose supervisor starts the first container,
/// and waits for GitHub to see it. Nothing is registered before that: each container registers
/// itself for one job.
public enum IsolatedSetup {
    public enum Step: Int, Sendable, CaseIterable {
        case checking, startingEngine, buildingImage, startingContainer, confirming
    }

    public enum Failure: Error, Equatable, Sendable {
        case github(String)
        case engine(String)
        /// The engine's virtual machine is smaller than the limits chosen.
        case engineTooSmall(String)
        case image(String)
        /// The first container did not connect: what the runner said, or why Helmr stopped waiting.
        case notConnected(String)

        public var explanation: String {
            switch self {
            case .github(let text), .engine(let text), .engineTooSmall(let text), .image(let text),
                 .notConnected(let text): text
            }
        }
    }

    public struct Services: Sendable {
        public var github: any GitHubAPI
        public var engine: any ContainerEngine
        public var images: ImageBuilds
        public var containerfile: String?
        /// Adds the runner to the fleet and checks it once.
        public var add: @Sendable (RunnerConfig) async -> Void
        /// The fleet's status of the runner, checked again.
        public var status: @Sendable (RunnerConfig) async -> RunnerStatus?
        /// Takes the runner out of the fleet again, after a failure or a cancel.
        public var remove: @Sendable (RunnerConfig) async -> Void
        public var pause: @Sendable (TimeInterval) async throws -> Void
        /// How long the first container may take to connect. Longer than the supervisor's own
        /// connect timeout, so its explanation arrives first.
        public var confirmTimeout: TimeInterval

        public init(github: any GitHubAPI, engine: any ContainerEngine, images: ImageBuilds, containerfile: String?,
                    add: @escaping @Sendable (RunnerConfig) async -> Void,
                    status: @escaping @Sendable (RunnerConfig) async -> RunnerStatus?,
                    remove: @escaping @Sendable (RunnerConfig) async -> Void,
                    pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
                    confirmTimeout: TimeInterval = IsolatedSupervisor.connectTimeout + 60) {
            self.github = github
            self.engine = engine
            self.images = images
            self.containerfile = containerfile
            self.add = add
            self.status = status
            self.remove = remove
            self.pause = pause
            self.confirmTimeout = confirmTimeout
        }
    }

    /// Returns the fork pull request approval policy when the repository is public, else nil.
    /// `building` hears the image build's steps.
    public static func run(_ config: RunnerConfig, services: Services,
                           building: @escaping @Sendable (BuildProgress) -> Void = { _ in },
                           report: @Sendable (Step) -> Void) async throws -> ForkApprovalPolicy? {
        guard let settings = config.isolated else { throw Failure.engine("This runner is not an isolated runner.") }
        let engine = services.engine
        let name = settings.engine.displayName

        report(.checking)
        let visibility: Visibility
        do {
            visibility = try await RepositoryCheck.visibility(of: services.github, readForkPolicy: true)
        } catch {
            throw Failure.github((error as? GitHubError)?.explanation ?? String(describing: error))
        }
        guard engine.isInstalled() else { throw Failure.engine("\(name) is not installed on this Mac.") }

        report(.startingEngine)
        if !(await engine.isRunning()) {
            do { try await engine.start() } catch {
                throw Failure.engine((error as? EngineError)?.explanation(settings.engine) ?? "\(name) did not start.")
            }
        }
        if let capacity = await engine.capacity(), settings.cpus > capacity.cpus || settings.memoryGB > capacity.memoryGB {
            throw Failure.engineTooSmall(
                "\(name) gives containers at most \(capacity.cpus) CPUs and \(capacity.memoryGB) GB of memory. Lower the limits in Advanced, or give \(name) more in its settings.")
        }

        report(.buildingImage)
        guard let containerfile = services.containerfile else {
            throw Failure.image("This copy of Helmr lacks its runner image recipe. Install Helmr again.")
        }
        let release: RunnerRelease
        do {
            release = try await services.github.latestLinuxRunnerRelease()
        } catch {
            throw Failure.github((error as? GitHubError)?.explanation ?? String(describing: error))
        }
        let image = RunnerImage(runnerVersion: release.version, containerfile: containerfile)
        do {
            try await services.images.ensure(image, containerfile: containerfile, release: release, on: engine,
                                             engineKey: ImageBuilds.engineKey(settings), progress: building)
        } catch {
            throw Failure.image("The runner image did not build. "
                + ((error as? EngineError)?.explanation(settings.engine) ?? String(describing: error)))
        }
        try Task.checkCancellation()

        report(.startingContainer)
        await services.add(config)
        report(.confirming)
        do {
            try await confirm(config, services: services)
        } catch {
            // Its own task: when setup was cancelled, the cleanup's network calls must still run.
            await Task { await services.remove(config) }.value
            throw error
        }
        if case .isPublic(let policy) = visibility { return policy ?? .unknown }
        return nil
    }

    /// Waits for GitHub to see the first container, checking every two seconds.
    private static func confirm(_ config: RunnerConfig, services: Services) async throws {
        var waited: TimeInterval = 0
        while true {
            let status = await services.status(config)
            switch status?.state {
            case .online?, .busy?: return
            case .needsAttention(let message)?: throw Failure.notConnected(message)
            default: break
            }
            guard waited < services.confirmTimeout else {
                throw Failure.notConnected(status?.details.logLine.map { "The runner said: \($0)" }
                    ?? "The first container did not connect to GitHub within \(Int(services.confirmTimeout / 60)) minutes.")
            }
            try await services.pause(2)
            waited += 2
        }
    }
}
