import Foundation

/// One container to run for one job.
public struct ContainerSpec: Sendable, Equatable {
    /// Also the container's id: every engine command takes it.
    public var name: String
    public var image: String
    public var labels: [String: String]
    /// Variables set inside the container. The engine's command line names them (`-e NAME`) and
    /// the values reach it only through the CLI process's own environment, so no value shows in
    /// `ps` or a shell history.
    public var environment: [String: String]
    public var cpus: Int
    public var memoryGB: Int

    public init(name: String, image: String, labels: [String: String], environment: [String: String],
                cpus: Int, memoryGB: Int) {
        self.name = name
        self.image = image
        self.labels = labels
        self.environment = environment
        self.cpus = cpus
        self.memoryGB = memoryGB
    }
}

/// The environment's values may be credentials: printing a spec shows the variables' names only.
extension ContainerSpec: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "ContainerSpec(name: \(name), image: \(image), labels: \(labels.sorted { $0.key < $1.key }), "
            + "environment: \(environment.keys.sorted()) <values redacted>, cpus: \(cpus), memoryGB: \(memoryGB))"
    }
    public var debugDescription: String { description }
}

public enum ContainerState: Sendable, Equatable {
    case running
    /// With the exit code, when the engine reports one.
    case exited(Int32?)
    /// Created, stopping, or a state Helmr does not know.
    case other(String)
}

public struct ContainerInfo: Sendable, Equatable {
    public var id: String
    public var labels: [String: String]
    public var state: ContainerState
    /// The image the engine says the container was started from, without the default registry
    /// (`helmr-runner:<tag>`, `alpine:3.20`). nil when the engine did not say, or named it only
    /// by an ID or a digest, neither of which names a tag.
    public var image: String?

    public init(id: String, labels: [String: String], state: ContainerState, image: String? = nil) {
        self.id = id
        self.labels = labels
        self.state = state
        self.image = image
    }
}

/// Where an engine's JSON could not be read, by coding path alone. Never a value from the
/// output: a container's environment holds its just-in-time configuration.
enum UnreadableOutput {
    /// `(at [0].State.Status)`, or `(not JSON)`.
    static func place(_ error: any Error) -> String {
        let path: [any CodingKey]
        switch error as? DecodingError {
        case .keyNotFound(let key, let context)?: path = context.codingPath + [key]
        case .dataCorrupted(let context)? where context.codingPath.isEmpty: return "(not JSON)"
        case .typeMismatch(_, let context)?, .valueNotFound(_, let context)?, .dataCorrupted(let context)?:
            path = context.codingPath
        default: return "(not JSON)"
        }
        guard !path.isEmpty else { return "(at the top level)" }
        let text = path.map { key in key.intValue.map { "[\($0)]" } ?? ".\(key.stringValue)" }.joined()
        return "(at \(text.hasPrefix(".") ? String(text.dropFirst()) : text))"
    }
}

public enum EngineError: Error, Equatable, Sendable {
    case notInstalled
    /// The engine is installed but not answering. Holds what its CLI said.
    case notRunning(String)
    /// A CLI call failed. Holds what it said on standard error, or its exit code.
    case command(String)
    case timedOut(String)

    /// One sentence for the panel and the setup window.
    public func explanation(_ engine: EngineKind) -> String {
        switch self {
        case .notInstalled: "\(engine.displayName) is not installed on this Mac."
        case .notRunning(let detail): "\(engine.displayName) is not running\(detail.isEmpty ? "." : ": \(detail)")"
        case .command(let detail): "\(engine.displayName) refused: \(detail)"
        case .timedOut(let what): "\(engine.displayName) did not finish \(what) in time."
        }
    }
}

/// The labels Helmr puts on every container it makes.
public enum ContainerLabels {
    /// The runner's service label: which runner the container belongs to.
    public static let runner = "app.helmr.runner"
    /// The id GitHub gave the container's just-in-time runner.
    public static let runnerID = "app.helmr.runner-id"
    /// When the container started, in whole seconds since 1970.
    public static let startedAt = "app.helmr.started"
    /// The image tag the container started from, so a relaunched Helmr knows which images are in use.
    public static let image = "app.helmr.image"
}

/// One engine CLI process attached to a container: its output, and when it ends.
public protocol ContainerAttachment: Sendable {
    /// The container's output, line by line, until the CLI process ends.
    var lines: AsyncStream<String> { get }
    /// Waits for the CLI process to end and returns its exit status.
    func exitCode() async -> Int32
    /// Ends the CLI process with SIGKILL, which it cannot forward: the container keeps running.
    func detach()
}

/// A container engine, driven through its command-line program.
public protocol ContainerEngine: Sendable {
    var kind: EngineKind { get }
    /// Whether `follow` ends by itself when the container exits. When it does not, Helmr polls
    /// `inspect` every 30 seconds for a container it reattached to.
    var followEndsWhenContainerExits: Bool { get }
    func isInstalled() -> Bool
    func isRunning() async -> Bool
    /// Starts the engine and returns once it answers.
    func start() async throws
    /// The CPUs and memory (in GB) one container can get at most, when the engine runs every
    /// container in one virtual machine of a fixed size. nil when containers are not limited
    /// by such a machine, or when the engine cannot say.
    func capacity() async -> (cpus: Int, memoryGB: Int)?
    func imageExists(_ tag: String) async throws -> Bool
    /// Builds `context/Containerfile` as `tag`, with these build arguments. `progress` hears each
    /// step as the build reaches it, from the CLI's output as it runs.
    func buildImage(tag: String, context: URL, arguments: [String: String],
                    progress: @escaping @Sendable (BuildProgress) -> Void) async throws
    func deleteImage(_ tag: String) async throws
    /// The images of `repository` on this engine, each as `repository:tag`. Never another
    /// repository's, and never an untagged image.
    func images(repository: String) async throws -> [String]
    /// Creates and starts a container in the foreground: the attachment's process is the engine
    /// CLI, its output the container's, and its exit status the container's.
    func run(_ spec: ContainerSpec) async throws -> any ContainerAttachment
    /// Follows the log of a container that is already running.
    func follow(_ id: String) async throws -> any ContainerAttachment
    /// nil when the engine has no container with this id.
    func inspect(_ id: String) async throws -> ContainerInfo?
    func stop(_ id: String) async throws
    func delete(_ id: String) async throws
    /// Every container, running or not, with the label `app.helmr.runner=<value>`.
    func containers(labelled value: String) async throws -> [ContainerInfo]
    /// Every container Helmr made, for any runner, running or not: those with the label
    /// `app.helmr.runner`, whatever its value.
    func helmrContainers() async throws -> [ContainerInfo]
}

public extension ContainerEngine {
    /// Builds without reporting progress.
    func buildImage(tag: String, context: URL, arguments: [String: String]) async throws {
        try await buildImage(tag: tag, context: context, arguments: arguments, progress: { _ in })
    }
}

/// Image references as engines print them.
enum ImageReference {
    /// `reference` without the `docker.io/library/` an engine may put in front. nil when it is
    /// empty, an image ID (`sha256:…`, or 12 to 64 hex digits) or holds a digest (`…@sha256:…`):
    /// none of those names a tag.
    static func short(_ reference: String) -> String? {
        var name = reference.trimmingCharacters(in: .whitespaces)
        if name.isEmpty || name.hasPrefix("sha256:") || name.contains("@") { return nil }
        if (12...64).contains(name.count), name.allSatisfy(\.isHexDigit) { return nil }
        for prefix in ["docker.io/library/", "docker.io/"] where name.hasPrefix(prefix) {
            name.removeFirst(prefix.count)
            break
        }
        return name
    }

    /// `reference` when it is a tag of `repository` on the default registry, without the
    /// `docker.io/library/` an engine may put in front. nil for any other reference.
    static func tag(_ reference: String, ofRepository repository: String) -> String? {
        guard let name = short(reference) else { return nil }
        let head = "\(repository):"
        guard name.hasPrefix(head) else { return nil }
        let tag = name.dropFirst(head.count)
        guard !tag.isEmpty, tag != "<none>", !tag.contains("@"), !tag.contains("/"), !tag.contains(":") else { return nil }
        return name
    }
}

/// Starts long-running child processes whose output is read line by line.
public protocol ProcessLaunching: Sendable {
    /// `environment` is added on top of this process's environment.
    func launch(_ executable: URL, _ arguments: [String], environment: [String: String]) throws -> any ContainerAttachment
}

public struct ProcessLauncher: ProcessLaunching {
    public init() {}

    public func launch(_ executable: URL, _ arguments: [String], environment: [String: String]) throws -> any ContainerAttachment {
        try LineProcess(executable: executable, arguments: arguments, environment: environment)
    }
}

/// Splits bytes into lines. A line may arrive in several pieces.
struct LineSplitter {
    private var pending = Data()

    mutating func append(_ data: Data) -> [String] {
        pending.append(data)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
            lines.append(Self.text(pending[pending.startIndex..<newline]))
            pending.removeSubrange(pending.startIndex...newline)
        }
        return lines
    }

    /// What is left when the output ends without a final newline.
    mutating func finish() -> [String] {
        defer { pending = Data() }
        return pending.isEmpty ? [] : [Self.text(pending)]
    }

    private static func text(_ bytes: Data) -> String {
        var line = String(decoding: bytes, as: UTF8.self)
        if line.hasSuffix("\r") { line.removeLast() }
        return line
    }
}

/// A child process whose standard output and error arrive as one stream of lines.
final class LineProcess: ContainerAttachment, @unchecked Sendable {
    let lines: AsyncStream<String>
    private let process = Process()
    private let lock = NSLock()
    private var status: Int32?
    private var waiters: [CheckedContinuation<Int32, Never>] = []

    init(executable: URL, arguments: [String], environment: [String: String]) throws {
        let (stream, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(2000))
        lines = stream
        process.executableURL = executable
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let splitter = LockedSplitter()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                for line in splitter.finish() { continuation.yield(line) }
                continuation.finish()
            } else {
                for line in splitter.append(data) { continuation.yield(line) }
            }
        }
        process.terminationHandler = { [weak self] finished in
            self?.finished(finished.terminationStatus)
        }
        try process.run()
        // This process's copy of the write end, so the read end sees the end of the output.
        try? pipe.fileHandleForWriting.close()
    }

    private final class LockedSplitter: @unchecked Sendable {
        private let lock = NSLock()
        private var splitter = LineSplitter()
        func append(_ data: Data) -> [String] { lock.withLock { splitter.append(data) } }
        func finish() -> [String] { lock.withLock { splitter.finish() } }
    }

    private func finished(_ code: Int32) {
        let waiting = lock.withLock { () -> [CheckedContinuation<Int32, Never>] in
            status = code
            defer { waiters = [] }
            return waiters
        }
        for waiter in waiting { waiter.resume(returning: code) }
    }

    func exitCode() async -> Int32 {
        await withCheckedContinuation { continuation in
            let done = lock.withLock { () -> Int32? in
                if let status { return status }
                waiters.append(continuation)
                return nil
            }
            if let done { continuation.resume(returning: done) }
        }
    }

    func detach() {
        guard process.isRunning else { return }
        kill(process.processIdentifier, SIGKILL)
    }
}
