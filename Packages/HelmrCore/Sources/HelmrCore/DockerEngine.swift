import Foundation

/// Docker Desktop, Colima and Kiri, through the `docker` CLI and one named Docker context.
/// They differ only in how they are started and in the context's name. Every container runs in
/// the engine's one Linux virtual machine.
public struct DockerEngine: ContainerEngine {
    public let kind: EngineKind
    public let context: String
    /// `docker logs --follow` ends when the container exits (checked by the Docker integration test).
    public let followEndsWhenContainerExits = true

    private let docker: URL?
    private let colima: URL?
    private let kiri: URL?
    private let commands: any CommandRunning
    private let launcher: any ProcessLaunching
    private let fileExists: @Sendable (String) -> Bool
    private let pause: @Sendable (TimeInterval) async -> Void

    /// `docker`, `colima` and `kiri` are the CLIs' paths, nil when not found (see `DockerCLI.locate`).
    public init(kind: EngineKind, context: String, docker: URL?, colima: URL?, kiri: URL? = nil, commands: any CommandRunning,
                launcher: any ProcessLaunching,
                fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                pause: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        precondition(kind != .appleContainer, "Apple container is AppleContainerEngine")
        self.kind = kind
        self.context = context
        self.docker = docker
        self.colima = colima
        self.kiri = kiri
        self.commands = commands
        self.launcher = launcher
        self.fileExists = fileExists
        self.pause = pause
    }

    /// `colima` for the default profile, `colima-<profile>` for another.
    static func colimaProfile(context: String) -> String {
        context.hasPrefix("colima-") ? String(context.dropFirst("colima-".count)) : "default"
    }

    // MARK: Command lines

    static func runArguments(_ spec: ContainerSpec) -> [String] {
        var arguments = ["run", "--name", spec.name]
        for (key, value) in spec.labels.sorted(by: { $0.key < $1.key }) {
            arguments += ["--label", "\(key)=\(value)"]
        }
        // The CLI must not pass a signal on: Helmr ends it with SIGKILL anyway, but a SIGTERM from
        // elsewhere would otherwise stop the job.
        arguments += ["--cpus", String(spec.cpus), "--memory", "\(spec.memoryGB)g", "--init", "--sig-proxy=false"]
        // The image is always built on this Mac: a missing one fails at once, never pulled from Docker Hub.
        arguments += ["--pull", "never"]
        for name in spec.environment.keys.sorted() {
            arguments += ["--env", name]
        }
        arguments.append(spec.image)
        return arguments
    }

    static func buildArguments(tag: String, context: URL, arguments: [String: String]) -> [String] {
        var result = ["build", "--tag", tag, "--file", context.appendingPathComponent("Containerfile").path]
        for (key, value) in arguments.sorted(by: { $0.key < $1.key }) {
            result += ["--build-arg", "\(key)=\(value)"]
        }
        result.append(context.path)
        return result
    }

    // MARK: Parsing

    /// The containers in `docker inspect --type container` output.
    static func parseInspect(_ json: String) throws -> [ContainerInfo] {
        struct Container: Decodable {
            /// `Image` is the reference the container was started with; the top-level `Image` is its ID.
            struct Config: Decodable { let Labels: [String: String]?; let Image: String? }
            struct State: Decodable { let Status: String; let ExitCode: Int32? }
            let Name: String
            let Config: Config
            let State: State
        }
        let containers: [Container]
        do {
            containers = try JSONDecoder().decode([Container].self, from: Data(json.utf8))
        } catch {
            throw EngineError.command("unreadable docker inspect output \(UnreadableOutput.place(error))")
        }
        return containers.map { container in
            let state: ContainerState = switch container.State.Status {
            case "running": .running
            case "exited", "dead": .exited(container.State.ExitCode)
            default: .other(container.State.Status)
            }
            let name = container.Name.hasPrefix("/") ? String(container.Name.dropFirst()) : container.Name
            return ContainerInfo(id: name, labels: container.Config.Labels ?? [:], state: state,
                                 image: container.Config.Image.flatMap(ImageReference.short))
        }
    }

    // MARK: ContainerEngine

    private func dockerCall(_ arguments: [String], timeout: TimeInterval = 60) async throws -> CommandResult {
        guard let docker else { throw EngineError.notInstalled }
        let result: CommandResult
        do {
            result = try await commands.run(docker, ["--context", context] + arguments, environment: [:], cwd: nil,
                                            timeout: timeout)
        } catch CommandError.timedOut {
            throw EngineError.timedOut("docker \(arguments.first ?? "")")
        }
        return result
    }

    private func checked(_ arguments: [String], timeout: TimeInterval = 60) async throws -> CommandResult {
        let result = try await dockerCall(arguments, timeout: timeout)
        guard result.exitCode == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw EngineError.command(detail.isEmpty ? "exit code \(result.exitCode)" : Phrase.clip(detail, limit: 200))
        }
        return result
    }

    public func isInstalled() -> Bool {
        guard docker != nil else { return false }
        return switch kind {
        case .dockerDesktop: fileExists("/Applications/Docker.app")
        case .colima: colima != nil
        case .kiri: kiri != nil
        case .appleContainer: false
        }
    }

    public func isRunning() async -> Bool {
        guard isInstalled() else { return false }
        if kind == .colima, let colima {
            let result = try? await commands.run(
                colima, ["status", "--profile", Self.colimaProfile(context: context)],
                environment: [:], cwd: nil, timeout: 15)
            return result?.exitCode == 0
        }
        if kind == .kiri, let kiri {
            // Unlike `docker info`, this leaves a sleeping VM asleep; it exits 1 when stopped.
            let result = try? await commands.run(kiri, ["engine", "status"], environment: [:], cwd: nil, timeout: 15)
            return result?.exitCode == 0
        }
        return (try? await dockerCall(["info", "--format", "{{.ServerVersion}}"], timeout: 15))?.exitCode == 0
    }

    public func start() async throws {
        guard isInstalled() else { throw EngineError.notInstalled }
        switch kind {
        case .colima:
            // The user's own profile, as it is: Helmr never changes an engine's settings.
            // --activate=false: Helmr never changes the user's current Docker context.
            guard let colima else { throw EngineError.notInstalled }
            let result = try await commands.run(
                colima, ["start", "--profile", Self.colimaProfile(context: context), "--activate=false"],
                environment: [:], cwd: nil, timeout: 300)
            guard result.exitCode == 0 else {
                throw EngineError.notRunning(Phrase.clip(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines), limit: 200))
            }
        case .dockerDesktop:
            _ = try await commands.run(URL(fileURLWithPath: "/usr/bin/open"), ["-g", "-a", "Docker"],
                                       environment: [:], cwd: nil, timeout: 30)
            // The app answers some seconds after it opens.
            for _ in 0..<60 {
                if await isRunning() { return }
                await pause(2)
            }
        case .kiri:
            // Starts the engine only: Helmr never changes the user's current Docker context.
            guard let kiri else { throw EngineError.notInstalled }
            let result = try await commands.run(kiri, ["engine", "start"], environment: [:], cwd: nil, timeout: 120)
            guard result.exitCode == 0 else {
                throw EngineError.notRunning(Phrase.clip(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines), limit: 200))
            }
        case .appleContainer:
            throw EngineError.notInstalled
        }
        guard await isRunning() else { throw EngineError.notRunning("it did not start within two minutes") }
    }

    /// The engine's virtual machine: every container shares it. nil when the engine does not say.
    public func capacity() async -> (cpus: Int, memoryGB: Int)? {
        if kind == .kiri { return await kiriCapacity() }
        guard let result = try? await checked(["info", "--format", "{{.NCPU}} {{.MemTotal}}"], timeout: 15) else {
            return nil
        }
        let parts = result.stdout.split(whereSeparator: \.isWhitespace)
        guard parts.count == 2, let cpus = Int(parts[0]), let bytes = Double(parts[1]) else { return nil }
        return Self.capacity(cpus: cpus, bytes: bytes)
    }

    /// Kiri's `docker info` says MemTotal 0 (its VM's memory balloons); its own status has the
    /// VM's size, and asking does not wake a sleeping VM.
    private func kiriCapacity() async -> (cpus: Int, memoryGB: Int)? {
        struct Status: Decodable {
            let cpus: Int
            let memoryBytes: Double
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let kiri,
              let result = try? await commands.run(kiri, ["engine", "status", "--json"], environment: [:], cwd: nil, timeout: 15),
              result.exitCode == 0,
              let status = try? decoder.decode(Status.self, from: Data(result.stdout.utf8))
        else { return nil }
        return Self.capacity(cpus: status.cpus, bytes: status.memoryBytes)
    }

    /// No memory reported means it is unknown, not that containers get none.
    private static func capacity(cpus: Int, bytes: Double) -> (cpus: Int, memoryGB: Int)? {
        guard cpus > 0, bytes > 0 else { return nil }
        return (cpus, max(1, Int((bytes / 1_073_741_824).rounded())))
    }

    public func imageExists(_ tag: String) async throws -> Bool {
        try await dockerCall(["image", "inspect", tag], timeout: 30).exitCode == 0
    }

    /// Read line by line as it runs, so its steps are known before it ends. Plain progress is
    /// asked for by variable, not with `--progress`: Docker's legacy builder, used when the buildx
    /// component is missing, refuses that option, ignores the variable, and prints `Step n/m` lines.
    public func buildImage(tag: String, context: URL, arguments: [String: String],
                           progress: @escaping @Sendable (BuildProgress) -> Void) async throws {
        guard let docker else { throw EngineError.notInstalled }
        let command = ["--context", self.context] + Self.buildArguments(tag: tag, context: context, arguments: arguments)
        var environment = ["BUILDKIT_PROGRESS": "plain"]
        // Kiri makes its own BuildKit builder, in a container in its VM, the one `docker build`
        // uses; in Kiri 0.3.2 it fetches packages at about 50 KB/s, so the runner image took most
        // of an hour. The daemon's classic builder builds the Containerfile, which needs nothing
        // BuildKit adds, at the VM's full speed, and leaves the user's builders as they are.
        if kind == .kiri { environment["DOCKER_BUILDKIT"] = "0" }
        let build = try launcher.launch(docker, command, environment: environment)
        try await BuildStream.run(build, timeout: 1800, what: "docker build", progress: progress)
    }

    /// An image already gone, deleted by another runner meanwhile, is not a failure.
    public func deleteImage(_ tag: String) async throws {
        let result = try await dockerCall(["image", "rm", tag])
        guard result.exitCode != 0, !result.stderr.lowercased().contains("no such image") else { return }
        let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        throw EngineError.command(detail.isEmpty ? "exit code \(result.exitCode)" : Phrase.clip(detail, limit: 200))
    }

    public func images(repository: String) async throws -> [String] {
        try await checked(["image", "ls", repository, "--format", "{{.Repository}}:{{.Tag}}"])
            .stdout.split(whereSeparator: \.isNewline)
            .compactMap { ImageReference.tag(String($0), ofRepository: repository) }
    }

    public func run(_ spec: ContainerSpec) async throws -> any ContainerAttachment {
        guard let docker else { throw EngineError.notInstalled }
        return try launcher.launch(docker, ["--context", context] + Self.runArguments(spec), environment: spec.environment)
    }

    public func follow(_ id: String) async throws -> any ContainerAttachment {
        guard let docker else { throw EngineError.notInstalled }
        return try launcher.launch(docker, ["--context", context, "logs", "--follow", id], environment: [:])
    }

    public func inspect(_ id: String) async throws -> ContainerInfo? {
        let result = try await dockerCall(["inspect", "--type", "container", id], timeout: 30)
        guard result.exitCode == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let lowered = detail.lowercased()
            // Only the CLI's own "it does not exist" means gone: any other failure must not make a running container look gone.
            if lowered.contains("no such container") || lowered.contains("no such object") { return nil }
            throw EngineError.command(detail.isEmpty ? "exit code \(result.exitCode)" : Phrase.clip(detail, limit: 200))
        }
        return try Self.parseInspect(result.stdout).first
    }

    public func stop(_ id: String) async throws {
        _ = try await checked(["stop", "--time", "10", id], timeout: 90)
    }

    public func delete(_ id: String) async throws {
        _ = try await checked(["rm", id])
    }

    public func containers(labelled value: String) async throws -> [ContainerInfo] {
        try await containers(filter: "label=\(ContainerLabels.runner)=\(value)")
    }

    public func helmrContainers() async throws -> [ContainerInfo] {
        try await containers(filter: "label=\(ContainerLabels.runner)")
    }

    private func containers(filter: String) async throws -> [ContainerInfo] {
        let names = try await checked(["ps", "--all", "--filter", filter, "--format", "{{.Names}}"])
            .stdout.split(whereSeparator: \.isNewline).map(String.init)
        guard !names.isEmpty else { return [] }
        let result = try await dockerCall(["inspect", "--type", "container"] + names)
        if result.exitCode != 0 {
            // A container deleted between the two calls is no longer there; the rest are printed.
            let errors = result.stderr.split(whereSeparator: \.isNewline).map { $0.lowercased() }
            let onlyGone = !errors.isEmpty && errors.allSatisfy { $0.contains("no such object") || $0.contains("no such container") }
            guard onlyGone else {
                let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw EngineError.command(detail.isEmpty ? "exit code \(result.exitCode)" : Phrase.clip(detail, limit: 200))
            }
            let printed = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return printed.isEmpty ? [] : try Self.parseInspect(printed)
        }
        return try Self.parseInspect(result.stdout)
    }
}

/// Where the `docker`, `colima` and `kiri` command-line programs are.
public enum DockerCLI {
    /// Kiri's own programs, linked into Kiri.app.
    static let kiriBin = NSHomeDirectory() + "/.kiri/bin"

    /// The first `docker` found: Homebrew's, then the one Docker Desktop installs, then Kiri's.
    public static func locate(isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> URL? {
        [
            "/opt/homebrew/bin/docker", "/usr/local/bin/docker",
            "/Applications/Docker.app/Contents/Resources/bin/docker",
            kiriBin + "/docker",
        ].first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }

    /// `kiri` where Kiri links it, then on the Homebrew path.
    public static func locateKiri(isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> URL? {
        [kiriBin + "/kiri", "/opt/homebrew/bin/kiri", "/usr/local/bin/kiri"]
            .first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }

    /// `colima` on the Homebrew path.
    public static func locateColima(isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> URL? {
        ["/opt/homebrew/bin/colima", "/usr/local/bin/colima"].first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }
}
