import Foundation

/// One engine as the setup list shows it.
public struct EngineStatus: Sendable, Equatable, Identifiable {
    public enum Availability: Sendable, Equatable {
        case ready
        /// Installed and stopped: Helmr starts it when a runner needs it.
        case notRunning
        case notInstalled
        /// Apple container needs macOS 26 or later.
        case needsNewerMacOS
    }

    public var kind: EngineKind
    public var availability: Availability
    /// The Docker context Helmr would use. nil for Apple container.
    public var dockerContext: String?

    public init(kind: EngineKind, availability: Availability, dockerContext: String? = nil) {
        self.kind = kind
        self.availability = availability
        self.dockerContext = dockerContext
    }

    public var id: EngineKind { kind }
    public var choosable: Bool { availability == .ready || availability == .notRunning }

    /// The word after the engine's name in the list.
    public var note: String {
        switch availability {
        case .ready: "ready"
        case .notRunning: "not running · Helmr starts it"
        case .notInstalled: "not installed"
        case .needsNewerMacOS: "needs macOS 26"
        }
    }
}

/// Finds the engines on this Mac and makes the engine an isolated runner uses.
public struct EngineDetector: Sendable {
    private let home: URL
    private let commands: any CommandRunning
    private let launcher: any ProcessLaunching
    private let macOSMajorVersion: Int
    private let isExecutable: @Sendable (String) -> Bool
    private let fileExists: @Sendable (String) -> Bool

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                commands: any CommandRunning = ProcessCommandRunner(), launcher: any ProcessLaunching = ProcessLauncher(),
                macOSMajorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
                fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) {
        self.home = home
        self.commands = commands
        self.launcher = launcher
        self.macOSMajorVersion = macOSMajorVersion
        self.isExecutable = isExecutable
        self.fileExists = fileExists
    }

    /// The engine for a runner's settings, on the context it stored.
    public func engine(for settings: IsolatedSettings) -> any ContainerEngine {
        switch settings.engine {
        case .appleContainer:
            return AppleContainerEngine(commands: commands, launcher: launcher, fileExists: isExecutable)
        case .dockerDesktop, .orbStack, .colima:
            return DockerEngine(
                kind: settings.engine, context: settings.dockerContext ?? settings.engine.defaultDockerContext ?? "default",
                docker: DockerCLI.locate(home: home, isExecutable: isExecutable),
                colima: DockerCLI.locateColima(isExecutable: isExecutable),
                commands: commands, launcher: launcher, fileExists: fileExists)
        }
    }

    /// The Colima context to use: `colima` when it exists, else the first `colima-<profile>`.
    func colimaContext() async -> String {
        guard let docker = DockerCLI.locate(home: home, isExecutable: isExecutable),
              let result = try? await commands.run(docker, ["context", "ls", "--format", "{{.Name}}"],
                                                   environment: [:], cwd: nil, timeout: 15),
              result.exitCode == 0
        else { return "colima" }
        let names = result.stdout.split(whereSeparator: \.isNewline).map(String.init)
        if names.contains("colima") { return "colima" }
        return names.first { $0.hasPrefix("colima-") } ?? "colima"
    }

    /// Every engine Helmr knows, in the order setup lists them, with its state now.
    public func detectAll() async -> [EngineStatus] {
        var statuses: [EngineStatus] = []
        for kind in EngineKind.allCases {
            if kind == .appleContainer, macOSMajorVersion < 26 {
                statuses.append(EngineStatus(kind: kind, availability: .needsNewerMacOS))
                continue
            }
            let context = kind == .colima ? await colimaContext() : kind.defaultDockerContext
            let engine = engine(for: IsolatedSettings(engine: kind, dockerContext: context))
            let availability: EngineStatus.Availability = !engine.isInstalled() ? .notInstalled
                : await engine.isRunning() ? .ready : .notRunning
            statuses.append(EngineStatus(kind: kind, availability: availability, dockerContext: context))
        }
        return statuses
    }
}
