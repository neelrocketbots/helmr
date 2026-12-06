import CryptoKit
import Foundation

private final class BundleToken {}

/// The isolated runners' image: GitHub's runner for Linux on arm64, built locally from the
/// Containerfile Helmr ships. Tagged `helmr-runner:<runner version>-<hash of the Containerfile>`,
/// so a new runner release or a changed Containerfile is a new tag, and so a new build.
public struct RunnerImage: Sendable, Equatable {
    public static let repository = "helmr-runner"
    /// Inside the container: the runner's output, which the entrypoint also writes there.
    public static let consoleFile = "/home/runner/.helmr/console.log"

    public var runnerVersion: String
    /// The first 12 hex digits of the Containerfile's SHA-256.
    public var containerfileHash: String

    public init(runnerVersion: String, containerfile: String) {
        self.runnerVersion = runnerVersion
        containerfileHash = String(SHA256.hash(data: Data(containerfile.utf8))
            .map { String(format: "%02x", $0) }.joined().prefix(12))
    }

    public var tag: String { "\(Self.repository):\(runnerVersion)-\(containerfileHash)" }

    /// The runner version in a tag Helmr made, or nil for any other tag.
    public static func runnerVersion(fromTag tag: String) -> String? {
        let prefix = "\(repository):"
        guard tag.hasPrefix(prefix) else { return nil }
        let rest = tag.dropFirst(prefix.count)
        guard let dash = rest.lastIndex(of: "-") else { return nil }
        let version = rest[..<dash]
        return version.isEmpty ? nil : String(version)
    }

    /// The Containerfile in Helmr's resources. nil only if the app was built without it.
    public static func bundledContainerfile() -> String? {
        // Looked up by hand: SwiftPM's generated Bundle.module calls fatalError when the bundle is missing.
        let name = "HelmrCore_HelmrCore.bundle"
        let own = Bundle(for: BundleToken.self).bundleURL
        let folders = [Bundle.main.resourceURL, Bundle.main.bundleURL, own, own.deletingLastPathComponent()]
        for folder in folders.compactMap({ $0 }) {
            guard let bundle = Bundle(url: folder.appendingPathComponent(name)),
                  let url = bundle.url(forResource: "Containerfile", withExtension: nil),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            return text
        }
        return nil
    }

    /// What the Containerfile's `ARG`s are set to.
    public static func buildArguments(_ release: RunnerRelease) -> [String: String] {
        ["RUNNER_VERSION": release.version, "RUNNER_URL": release.assetURL.absoluteString, "RUNNER_SHA256": release.sha256]
    }

    /// Writes `containerfile` alone into `directory`, emptied first, as the build context.
    public static func prepareContext(_ containerfile: String, in directory: URL) throws -> URL {
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try containerfile.write(to: directory.appendingPathComponent("Containerfile"), atomically: true, encoding: .utf8)
        return directory
    }
}

public extension HelmrPaths {
    /// Where Helmr writes the Containerfile before each image build, one folder per build.
    var imageContextDir: URL { helmrDir.appendingPathComponent("_image") }
    /// The output of an isolated runner's current container, and of the one before it.
    func containerLog(_ config: RunnerConfig) -> URL { logDir(config).appendingPathComponent("container.log") }
    func previousContainerLog(_ config: RunnerConfig) -> URL {
        logDir(config).appendingPathComponent("container.previous.log")
    }
}

/// Builds runner images, once per engine and tag however many runners ask, and remembers which
/// runner uses which tag, so an image no runner uses any more can be deleted.
public actor ImageBuilds {
    private let contextRoot: URL
    private var running: [String: Task<Void, any Error>] = [:]
    /// Who hears each running build's progress.
    private var listeners: [String: BuildListeners] = [:]
    /// Callers waiting on each running build. Tests read it to know a second caller has joined.
    private var waiting: [String: Int] = [:]
    /// Per engine: the tag each runner uses.
    private var used: [String: [String: String]] = [:]
    /// Per engine: tags `ensure` is building or checking, or has made, that no runner uses yet,
    /// with how many calls asked. Held, so no sweep deletes an image a runner is about to use.
    private var pending: [String: [String: Int]] = [:]

    public init(contextRoot: URL) {
        self.contextRoot = contextRoot
    }

    func waitingCount(_ image: RunnerImage, engineKey: String) -> Int {
        waiting["\(engineKey) \(image.tag)"] ?? 0
    }

    /// Engines are told apart by kind and Docker context: each keeps its own images.
    public static func engineKey(_ settings: IsolatedSettings) -> String {
        [settings.engine.rawValue, settings.dockerContext].compactMap { $0 }.joined(separator: ":")
    }

    /// Returns once `image` exists on the engine, building it if it does not. `progress` hears the
    /// build's steps; a caller that joins a build under way hears at once how far it has got.
    public func ensure(_ image: RunnerImage, containerfile: String, release: RunnerRelease,
                       on engine: any ContainerEngine, engineKey: String,
                       progress: @escaping @Sendable (BuildProgress) -> Void = { _ in }) async throws {
        let key = "\(engineKey) \(image.tag)"
        let task: Task<Void, any Error>
        let heard: BuildListeners
        if let build = running[key], let listening = listeners[key] {
            task = build
            heard = listening
        } else {
            let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16)
            let folder = contextRoot.appendingPathComponent(String(digest))
            heard = BuildListeners()
            task = Task { [heard] in
                if try await engine.imageExists(image.tag) { return }
                let context = try RunnerImage.prepareContext(containerfile, in: folder)
                defer { try? FileManager.default.removeItem(at: context) }
                try await engine.buildImage(tag: image.tag, context: context,
                                            arguments: RunnerImage.buildArguments(release), progress: heard.send)
            }
            running[key] = task
            listeners[key] = heard
        }
        let listener = heard.add(progress)
        waiting[key, default: 0] += 1
        pending[engineKey, default: [:]][image.tag, default: 0] += 1
        defer {
            heard.remove(listener)
            waiting[key, default: 1] -= 1
            if waiting[key] == 0 { waiting[key] = nil }
            if running[key] == task {
                running[key] = nil
                listeners[key] = nil
            }
        }
        do {
            try await task.value
        } catch {
            // A tag `use` took meanwhile is no longer pending.
            if let count = pending[engineKey]?[image.tag] {
                pending[engineKey]?[image.tag] = count > 1 ? count - 1 : nil
            }
            throw error
        }
    }

    /// Every tag on this engine that a runner uses, or that `ensure` is making or made for a runner
    /// that has not used it yet. A sweep deletes no tag in it.
    public func held(engineKey: String) -> Set<String> {
        Set(used[engineKey, default: [:]].values).union(pending[engineKey, default: [:]].keys)
    }

    /// The runner now uses `tag`. Returns the tags on this engine that no runner uses any more.
    public func use(_ tag: String, runner: String, engineKey: String) -> [String] {
        let before = Set(used[engineKey, default: [:]].values)
        used[engineKey, default: [:]][runner] = tag
        pending[engineKey]?[tag] = nil
        return unheld(before, engineKey: engineKey)
    }

    /// The runner is gone. Returns the tags on this engine that no runner uses any more.
    public func forget(runner: String, engineKey: String) -> [String] {
        let before = Set(used[engineKey, default: [:]].values)
        used[engineKey]?[runner] = nil
        return unheld(before, engineKey: engineKey)
    }

    private func unheld(_ tags: Set<String>, engineKey: String) -> [String] {
        tags.subtracting(held(engineKey: engineKey)).sorted()
    }
}

/// The callers waiting on one build, each told of its progress, and the progress so far.
private final class BuildListeners: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: BuildProgress?
    private var listeners: [UUID: @Sendable (BuildProgress) -> Void] = [:]

    /// Adds a listener, and tells it at once how far the build has got.
    func add(_ listener: @escaping @Sendable (BuildProgress) -> Void) -> UUID {
        let id = UUID()
        let now = lock.withLock { () -> BuildProgress? in
            listeners[id] = listener
            return latest
        }
        if let now { listener(now) }
        return id
    }

    func remove(_ id: UUID) {
        lock.withLock { listeners[id] = nil }
    }

    @Sendable func send(_ progress: BuildProgress) {
        let told = lock.withLock { () -> [@Sendable (BuildProgress) -> Void] in
            latest = progress
            return Array(listeners.values)
        }
        for listener in told { listener(progress) }
    }
}
