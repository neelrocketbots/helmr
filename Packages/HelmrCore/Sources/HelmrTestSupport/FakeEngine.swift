import Foundation
import HelmrCore

/// A container's output and exit, played by the test.
final class FakeAttachment: ContainerAttachment, @unchecked Sendable {
    let lines: AsyncStream<String>
    private let continuation: AsyncStream<String>.Continuation
    private let lock = NSLock()
    private var code: Int32?
    private var waiters: [CheckedContinuation<Int32, Never>] = []
    private var wasDetached = false
    /// Runs when the process ends, before anyone waiting hears of it.
    var onEnd: (@Sendable (Int32) -> Void)?

    init() {
        (lines, continuation) = AsyncStream<String>.makeStream()
    }

    var detached: Bool { lock.withLock { wasDetached } }
    var ended: Bool { lock.withLock { code != nil } }

    func emit(_ line: String) { continuation.yield(line) }

    /// The CLI process ends with this status: its output ends first, as a real one's does.
    func end(_ status: Int32) {
        let waiting = lock.withLock { () -> [CheckedContinuation<Int32, Never>]? in
            guard code == nil else { return nil }
            code = status
            defer { waiters = [] }
            return waiters
        }
        guard let waiting else { return }
        continuation.finish()
        onEnd?(status)
        for waiter in waiting { waiter.resume(returning: status) }
    }

    func exitCode() async -> Int32 {
        await withCheckedContinuation { continuation in
            let done = lock.withLock { () -> Int32? in
                if let code { return code }
                waiters.append(continuation)
                return nil
            }
            if let done { continuation.resume(returning: done) }
        }
    }

    /// The CLI itself fails: it prints its own error, which is not in the container's log, then ends.
    func fail(_ status: Int32, saying error: String) {
        emit(error)
        end(status)
    }

    /// SIGKILL to the CLI: it ends with 137 and the container keeps running.
    func detach() {
        lock.withLock { wasDetached = true }
        end(137)
    }
}

/// An engine with containers in memory. Containers are named by their spec, as the real ones are.
final class FakeContainerEngine: ContainerEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var state = State()

    private struct State {
        var installed = true
        var running = true
        var containers: [String: ContainerInfo] = [:]
        var order: [String] = []
        var attachments: [String: FakeAttachment] = [:]
        /// Containers whose attachment is a `follow`, not the `run` that started them.
        var followed: Set<String> = []
        var images: Set<String> = []
        var calls: [String] = []
        var runs: [ContainerSpec] = []
        var builds: [(tag: String, arguments: [String: String])] = []
    }

    let kind: EngineKind
    var followEndsWhenContainerExits = true
    /// When set, `start` throws this and the engine stays stopped.
    var startError: EngineError?
    var buildError: EngineError?
    var runError: EngineError?
    var stopError: EngineError?
    var deleteError: EngineError?
    var listError: EngineError?
    /// When set, `images(repository:)` throws this.
    var imageListError: EngineError?
    /// When set, `follow` records the call and throws this.
    var followError: EngineError?
    /// When set, `inspect` throws this.
    var inspectError: EngineError?
    /// false: `inspect` reports an exited container without its exit code, as Apple's `container` does.
    var inspectReportsExitCodes = true
    var capacityAnswer: (cpus: Int, memoryGB: Int)?
    /// When set, `buildImage` waits at it.
    var buildGate: Gate?
    /// What `buildImage` reports, in order, before it waits at `buildGate`.
    var buildProgress: [BuildProgress] = []
    /// What `buildImage` reports after it passed `buildGate`.
    var lateBuildProgress: [BuildProgress] = []

    init(kind: EngineKind = .appleContainer) {
        self.kind = kind
    }

    private func with<T>(_ body: (inout State) -> T) -> T { lock.withLock { body(&state) } }

    var installed: Bool {
        get { with { $0.installed } }
        set { with { $0.installed = newValue } }
    }
    var running: Bool {
        get { with { $0.running } }
        set { with { $0.running = newValue } }
    }
    var images: Set<String> {
        get { with { $0.images } }
        set { with { $0.images = newValue } }
    }
    var calls: [String] { with { $0.calls } }
    var runs: [ContainerSpec] { with { $0.runs } }
    var builds: [(tag: String, arguments: [String: String])] { with { $0.builds } }
    /// Every container the engine has, oldest first.
    var all: [ContainerInfo] { with { s in s.order.compactMap { s.containers[$0] } } }
    var live: [ContainerInfo] { all.filter { $0.state == .running } }

    func attachment(_ id: String) -> FakeAttachment? { with { $0.attachments[id] } }
    /// The attachment of the newest container.
    var latest: FakeAttachment? { with { s in s.order.last.flatMap { s.attachments[$0] } } }

    /// A container that was there before the test began, as after a relaunch of Helmr.
    func adopt(_ info: ContainerInfo) {
        with {
            $0.containers[info.id] = info
            $0.order.append(info.id)
        }
    }

    /// The container's process exits by itself with this code. A `run` attachment ends with the
    /// same code; a `follow` ends with 0, and only if the engine's follow ends at an exit.
    func exit(_ id: String, code: Int32) {
        let (attachment, followed) = with { s -> (FakeAttachment?, Bool) in
            s.containers[id]?.state = .exited(code)
            return (s.attachments[id], s.followed.contains(id))
        }
        endAttachment(attachment, followed: followed, code: code)
    }

    private func endAttachment(_ attachment: FakeAttachment?, followed: Bool, code: Int32) {
        if !followed {
            attachment?.end(code)
        } else if followEndsWhenContainerExits {
            attachment?.end(0)
        }
    }

    private func record(_ call: String) { with { $0.calls.append(call) } }

    func isInstalled() -> Bool { installed }
    func isRunning() async -> Bool { installed && running }

    func start() async throws {
        record("start")
        if let startError { throw startError }
        running = true
    }

    func capacity() async -> (cpus: Int, memoryGB: Int)? { capacityAnswer }

    func imageExists(_ tag: String) async throws -> Bool {
        guard running else { throw EngineError.notRunning("") }
        return images.contains(tag)
    }

    func buildImage(tag: String, context: URL, arguments: [String: String],
                    progress: @escaping @Sendable (BuildProgress) -> Void) async throws {
        record("build \(tag)")
        with { $0.builds.append((tag, arguments)) }
        for step in buildProgress { progress(step) }
        if let buildGate { try await buildGate.pass() }
        for step in lateBuildProgress { progress(step) }
        if let buildError { throw buildError }
        with { _ = $0.images.insert(tag) }
    }

    func deleteImage(_ tag: String) async throws {
        record("deleteImage \(tag)")
        with { _ = $0.images.remove(tag) }
    }

    func images(repository: String) async throws -> [String] {
        guard running else { throw EngineError.notRunning("") }
        if let imageListError { throw imageListError }
        return images.filter { $0.hasPrefix("\(repository):") }.sorted()
    }

    /// Like the real engines' CLIs, a run the engine cannot serve still starts the CLI, which
    /// exits at once and makes no container: 1 when the engine is stopped, 125 when the image is
    /// missing. `runError` stands for a CLI that could not be started at all.
    func run(_ spec: ContainerSpec) async throws -> any ContainerAttachment {
        record("run \(spec.name)")
        if let runError { throw runError }
        let attachment = FakeAttachment()
        guard running, images.contains(spec.image) else {
            attachment.emit(running ? "Unable to find image '\(spec.image)' locally" : "Cannot connect to the engine")
            attachment.end(running ? 125 : 1)
            return attachment
        }
        with {
            $0.runs.append(spec)
            $0.containers[spec.name] = ContainerInfo(id: spec.name, labels: spec.labels, state: .running, image: spec.image)
            $0.order.append(spec.name)
            $0.attachments[spec.name] = attachment
        }
        return attachment
    }

    func follow(_ id: String) async throws -> any ContainerAttachment {
        record("follow \(id)")
        if let followError { throw followError }
        let attachment = FakeAttachment()
        let running = with { s -> Bool in
            s.attachments[id] = attachment
            s.followed.insert(id)
            return s.containers[id]?.state == .running
        }
        if !running { attachment.end(0) } // the log of a stopped container is printed, and that is all
        return attachment
    }

    func inspect(_ id: String) async throws -> ContainerInfo? {
        guard running else { throw EngineError.notRunning("") }
        if let inspectError { throw inspectError }
        let info = with { $0.containers[id] }
        if !inspectReportsExitCodes, var info, case .exited = info.state {
            info.state = .exited(nil)
            return info
        }
        return info
    }

    /// Stopping ends the container's process with 143, so its CLI process ends too.
    func stop(_ id: String) async throws {
        record("stop \(id)")
        if let stopError { throw stopError }
        let (attachment, followed) = with { s -> (FakeAttachment?, Bool) in
            guard s.containers[id]?.state == .running else { return (nil, false) }
            s.containers[id]?.state = .exited(143)
            return (s.attachments[id], s.followed.contains(id))
        }
        endAttachment(attachment, followed: followed, code: 143)
    }

    /// Like the real engines, refuses to delete a running container.
    func delete(_ id: String) async throws {
        record("delete \(id)")
        if let deleteError { throw deleteError }
        let wasRunning = with { s -> Bool in
            if s.containers[id]?.state == .running { return true }
            s.containers[id] = nil
            s.order.removeAll { $0 == id }
            return false
        }
        if wasRunning { throw EngineError.command("container \(id) is running") }
    }

    func containers(labelled value: String) async throws -> [ContainerInfo] {
        guard running else { throw EngineError.notRunning("") }
        if let listError { throw listError }
        return all.filter { $0.labels[ContainerLabels.runner] == value }
    }

    func helmrContainers() async throws -> [ContainerInfo] {
        guard running else { throw EngineError.notRunning("") }
        if let listError { throw listError }
        return all.filter { $0.labels[ContainerLabels.runner] != nil }
    }
}

/// Records every process it is asked to start and hands back an attachment the test plays.
final class FakeLauncher: ProcessLaunching, @unchecked Sendable {
    struct Launch: Equatable {
        var executable: String
        var arguments: [String]
        var environment: [String: String]
    }
    private let lock = NSLock()
    private var recorded: [Launch] = []
    private var made: [FakeAttachment] = []
    var launches: [Launch] { lock.withLock { recorded } }
    var attachments: [FakeAttachment] { lock.withLock { made } }
    /// Plays each new attachment as it is handed back: its output and its end.
    var play: (@Sendable (FakeAttachment) -> Void)?

    func launch(_ executable: URL, _ arguments: [String], environment: [String: String]) throws -> any ContainerAttachment {
        let attachment = FakeAttachment()
        lock.withLock {
            recorded.append(Launch(executable: executable.path, arguments: arguments, environment: environment))
            made.append(attachment)
        }
        play?(attachment)
        return attachment
    }
}
