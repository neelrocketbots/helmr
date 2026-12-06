import Foundation

/// Apple's `container` tool: every container is its own small Linux virtual machine.
public struct AppleContainerEngine: ContainerEngine {
    public static let defaultExecutable = URL(fileURLWithPath: "/usr/local/bin/container")

    public let kind = EngineKind.appleContainer
    /// Checked by `EngineIntegrationTests`: container 1.7.1's `logs --follow` keeps waiting after the
    /// container exits. A follow of the console file ends then, but not with the container's code.
    public let followEndsWhenContainerExits = false

    private let executable: URL
    private let commands: any CommandRunning
    private let launcher: any ProcessLaunching
    private let fileExists: @Sendable (String) -> Bool

    public init(executable: URL = defaultExecutable, commands: any CommandRunning, launcher: any ProcessLaunching,
                fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) {
        self.executable = executable
        self.commands = commands
        self.launcher = launcher
        self.fileExists = fileExists
    }

    // MARK: Command lines

    static func runArguments(_ spec: ContainerSpec) -> [String] {
        // `--progress none`: the CLI would otherwise print "[n/6] ..." lines into the runner log.
        // container 1.7.1 has no option to refuse a pull, so a missing image is looked up in a registry.
        var arguments = ["run", "--progress", "none", "--name", spec.name]
        for (key, value) in spec.labels.sorted(by: { $0.key < $1.key }) {
            arguments += ["--label", "\(key)=\(value)"]
        }
        arguments += ["--cpus", String(spec.cpus), "--memory", "\(spec.memoryGB)G", "--init"]
        // By name only: the values come from the CLI's own environment.
        for name in spec.environment.keys.sorted() {
            arguments += ["--env", name]
        }
        arguments.append(spec.image)
        return arguments
    }

    static func buildArguments(tag: String, context: URL, arguments: [String: String]) -> [String] {
        // Plain progress: one line per event, steps as `#7 [3/5] RUN …`, read for the build's progress.
        var result = ["build", "--progress", "plain", "--tag", tag, "--file", context.appendingPathComponent("Containerfile").path]
        for (key, value) in arguments.sorted(by: { $0.key < $1.key }) {
            result += ["--build-arg", "\(key)=\(value)"]
        }
        result.append(context.path)
        return result
    }

    // MARK: Parsing

    private struct Snapshot: Decodable {
        struct Configuration: Decodable {
            struct Image: Decodable { let reference: String? }
            let id: String
            let labels: [String: String]?
            /// nil when missing or in a shape this version does not know: only the image is
            /// then unknown, and the list still reads.
            let image: Image?

            enum CodingKeys: String, CodingKey { case id, labels, image }

            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                id = try container.decode(String.self, forKey: .id)
                labels = try container.decodeIfPresent([String: String].self, forKey: .labels)
                image = try? container.decodeIfPresent(Image.self, forKey: .image)
            }
        }
        /// A plain string in some versions, an object with `state` in others.
        enum Status: Decodable {
            case text(String)
            init(from decoder: any Decoder) throws {
                if let text = try? decoder.singleValueContainer().decode(String.self) {
                    self = .text(text)
                    return
                }
                struct Object: Decodable { let state: String }
                self = .text(try Object(from: decoder).state)
            }
        }
        let configuration: Configuration
        let status: Status
    }

    /// The containers in `container list --format json` or `container inspect` output.
    static func parseContainers(_ json: String) throws -> [ContainerInfo] {
        let snapshots: [Snapshot]
        do {
            snapshots = try JSONDecoder().decode([Snapshot].self, from: Data(json.utf8))
        } catch {
            throw EngineError.command("unreadable container list: \(Phrase.clip(json, limit: 120))")
        }
        return snapshots.map { snapshot in
            let state: ContainerState
            switch snapshot.status {
            case .text(let text) where text.lowercased() == "running": state = .running
            case .text(let text) where ["stopped", "exited"].contains(text.lowercased()): state = .exited(nil)
            case .text(let text): state = .other(text)
            }
            return ContainerInfo(id: snapshot.configuration.id, labels: snapshot.configuration.labels ?? [:], state: state,
                                 image: snapshot.configuration.image?.reference.flatMap(ImageReference.short))
        }
    }

    /// The tags of `repository` in `container image list --format json` output. Each image names
    /// itself in full there, as `docker.io/library/<repository>:<tag>`.
    static func parseImages(_ json: String, repository: String) throws -> [String] {
        struct Image: Decodable {
            struct Configuration: Decodable { let name: String? }
            let configuration: Configuration?
        }
        let images: [Image]
        do {
            images = try JSONDecoder().decode([Image].self, from: Data(json.utf8))
        } catch {
            throw EngineError.command("unreadable image list: \(Phrase.clip(json, limit: 120))")
        }
        return images.compactMap { $0.configuration?.name.flatMap { ImageReference.tag($0, ofRepository: repository) } }
    }

    static func saysRunning(_ result: CommandResult) -> Bool {
        let text = (result.stdout + result.stderr).lowercased()
        return result.exitCode == 0 && text.contains("running") && !text.contains("not running")
    }

    // MARK: ContainerEngine

    private func call(_ arguments: [String], timeout: TimeInterval = 60) async throws -> CommandResult {
        let result: CommandResult
        do {
            result = try await commands.run(executable, arguments, environment: [:], cwd: nil, timeout: timeout)
        } catch CommandError.timedOut {
            throw EngineError.timedOut(arguments.prefix(2).joined(separator: " "))
        }
        guard result.exitCode == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw EngineError.command(detail.isEmpty ? "exit code \(result.exitCode)" : Phrase.clip(detail, limit: 200))
        }
        return result
    }

    public func isInstalled() -> Bool { fileExists(executable.path) }

    public func isRunning() async -> Bool {
        guard isInstalled(),
              let result = try? await commands.run(executable, ["system", "status"], environment: [:], cwd: nil, timeout: 15)
        else { return false }
        return Self.saysRunning(result)
    }

    public func start() async throws {
        guard isInstalled() else { throw EngineError.notInstalled }
        // The first start offers to install the default Linux kernel; with no one to answer, accept.
        _ = try await call(["system", "start", "--enable-kernel-install"], timeout: 300)
        guard await isRunning() else { throw EngineError.notRunning("it did not start") }
    }

    /// Each container is its own virtual machine, limited only by this Mac.
    public func capacity() async -> (cpus: Int, memoryGB: Int)? { nil }

    public func imageExists(_ tag: String) async throws -> Bool {
        let result = try await commands.run(executable, ["image", "inspect", tag], environment: [:], cwd: nil, timeout: 30)
        return result.exitCode == 0
    }

    /// Read line by line as it runs, so its steps are known before it ends.
    public func buildImage(tag: String, context: URL, arguments: [String: String],
                           progress: @escaping @Sendable (BuildProgress) -> Void) async throws {
        let build = try launcher.launch(executable, Self.buildArguments(tag: tag, context: context, arguments: arguments),
                                        environment: [:])
        try await BuildStream.run(build, timeout: 1800, what: "build --tag", progress: progress)
    }

    /// An image already gone, deleted by another runner meanwhile, is not a failure. container
    /// 1.7.1 does not say why a delete failed ("failed to delete one or more images"), so the
    /// image is looked up: the failure stands only while it is still there.
    public func deleteImage(_ tag: String) async throws {
        do {
            _ = try await call(["image", "delete", tag])
        } catch {
            if (try? await imageExists(tag)) == false { return }
            throw error
        }
    }

    public func images(repository: String) async throws -> [String] {
        try Self.parseImages(try await call(["image", "list", "--format", "json"]).stdout, repository: repository)
    }

    public func run(_ spec: ContainerSpec) async throws -> any ContainerAttachment {
        try launcher.launch(executable, Self.runArguments(spec), environment: spec.environment)
    }

    /// Reads the console file the entrypoint writes inside the container, from its first line:
    /// container 1.7.1 stops keeping a container's output once the `container run` that started it
    /// is gone, so after a relaunch `logs` would never show what came next. The `exec` ends when
    /// the container stops. A container from an older image has no such file, and `tail -F` would
    /// wait for it forever: its log is read instead. Only a plain "no such file" (`test` exits 1 and
    /// the CLI says nothing) means that. Any other failure of the check throws, and the supervisor
    /// tries again: read through `logs`, a container from a new image would lose its later lines.
    public func follow(_ id: String) async throws -> any ContainerAttachment {
        let arguments = ["exec", id, "test", "-f", RunnerImage.consoleFile]
        let check: CommandResult
        do {
            check = try await commands.run(executable, arguments, environment: [:], cwd: nil, timeout: 15)
        } catch CommandError.timedOut {
            throw EngineError.timedOut(arguments.prefix(2).joined(separator: " "))
        }
        let said = check.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        switch check.exitCode {
        case 0:
            return try launcher.launch(executable, ["exec", id, "tail", "-n", "+1", "-F", RunnerImage.consoleFile],
                                       environment: [:])
        case 1 where said.isEmpty:
            return try launcher.launch(executable, ["logs", "--follow", id], environment: [:])
        default:
            throw EngineError.command(said.isEmpty ? "exit code \(check.exitCode)" : Phrase.clip(said, limit: 200))
        }
    }

    public func inspect(_ id: String) async throws -> ContainerInfo? {
        let result = try await commands.run(executable, ["inspect", id], environment: [:], cwd: nil, timeout: 30)
        guard result.exitCode == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.lowercased().contains("not found") { return nil }
            throw EngineError.command(detail.isEmpty ? "exit code \(result.exitCode)" : Phrase.clip(detail, limit: 200))
        }
        return try Self.parseContainers(result.stdout).first { $0.id == id }
    }

    public func stop(_ id: String) async throws {
        _ = try await call(["stop", id], timeout: 90)
    }

    public func delete(_ id: String) async throws {
        _ = try await call(["delete", id])
    }

    public func containers(labelled value: String) async throws -> [ContainerInfo] {
        let result = try await call(["list", "--all", "--format", "json"])
        return try Self.parseContainers(result.stdout).filter { $0.labels[ContainerLabels.runner] == value }
    }

    public func helmrContainers() async throws -> [ContainerInfo] {
        let result = try await call(["list", "--all", "--format", "json"])
        return try Self.parseContainers(result.stdout).filter { $0.labels[ContainerLabels.runner] != nil }
    }
}
