import Foundation

/// A container engine an isolated runner can use.
public enum EngineKind: String, Codable, Sendable, CaseIterable, Hashable {
    case appleContainer = "apple-container"
    case dockerDesktop = "docker-desktop"
    case orbStack = "orbstack"
    case colima

    public var displayName: String {
        switch self {
        case .appleContainer: "Apple container"
        case .dockerDesktop: "Docker Desktop"
        case .orbStack: "OrbStack"
        case .colima: "Colima"
        }
    }

    /// The Docker context the engine's own installer creates. nil for Apple container.
    public var defaultDockerContext: String? {
        switch self {
        case .appleContainer: nil
        case .dockerDesktop: "desktop-linux"
        case .orbStack: "orbstack"
        case .colima: "colima"
        }
    }

    /// Where to get the engine.
    public var installURL: URL {
        switch self {
        case .appleContainer: URL(string: "https://github.com/apple/container/releases")!
        case .dockerDesktop: URL(string: "https://www.docker.com/products/docker-desktop/")!
        case .orbStack: URL(string: "https://orbstack.dev/download")!
        case .colima: URL(string: "https://github.com/abiosoft/colima#installation")!
        }
    }
}

/// How an isolated runner runs its containers. Stored with the runner, so it keeps using the
/// same engine and Docker context when the user switches their current Docker context.
public struct IsolatedSettings: Codable, Sendable, Equatable, Hashable {
    public var engine: EngineKind
    /// The Docker context, for the three Docker engines. nil for Apple container.
    public var dockerContext: String?
    /// CPUs and memory each job's container may use.
    public var cpus: Int
    public var memoryGB: Int

    public static let defaultCPUs = 4
    public static let defaultMemoryGB = 8

    public init(engine: EngineKind, dockerContext: String? = nil, cpus: Int = defaultCPUs,
                memoryGB: Int = defaultMemoryGB) {
        self.engine = engine
        self.dockerContext = dockerContext ?? engine.defaultDockerContext
        self.cpus = cpus
        self.memoryGB = memoryGB
    }

    /// 4 CPUs and 8 GB, or what this Mac has if that is less.
    public static func defaults(engine: EngineKind, dockerContext: String? = nil,
                                machineCPUs: Int, machineMemoryGB: Int) -> IsolatedSettings {
        IsolatedSettings(engine: engine, dockerContext: dockerContext,
                         cpus: max(1, min(defaultCPUs, machineCPUs)),
                         memoryGB: max(1, min(defaultMemoryGB, machineMemoryGB)))
    }
}

/// Where a runner's jobs run.
public enum RunnerKind: Sendable, Equatable, Hashable {
    /// On this Mac, as the logged-in user: today's runner, kept going by launchd.
    case host
    /// In a fresh Linux container per job.
    case isolated(IsolatedSettings)
}
