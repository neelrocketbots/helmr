import CryptoKit
import Foundation

/// The isolated runners' image: GitHub's runner for Linux on arm64, built locally from the
/// Containerfile Helmr ships. Tagged `helmr-runner:<runner version>-<hash of the Containerfile>`,
/// so a new runner release or a changed Containerfile is a new tag, and so a new build.
public struct RunnerImage: Sendable, Equatable {
    public static let repository = "helmr-runner"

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
        guard tag.hasPrefix(prefix), let dash = tag.lastIndex(of: "-") else { return nil }
        let version = tag[tag.index(tag.startIndex, offsetBy: prefix.count)..<dash]
        return version.isEmpty ? nil : String(version)
    }

    /// The Containerfile in Helmr's resources. nil only if the app was built without it.
    public static func bundledContainerfile() -> String? {
        guard let url = Bundle.module.url(forResource: "Containerfile", withExtension: nil) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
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
    var imageContextDir: URL { home.appendingPathComponent(".helmr/_image") }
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
    /// Per engine: the tag each runner uses.
    private var used: [String: [String: String]] = [:]

    public init(contextRoot: URL) {
        self.contextRoot = contextRoot
    }

    /// Engines are told apart by kind and Docker context: each keeps its own images.
    public static func engineKey(_ settings: IsolatedSettings) -> String {
        [settings.engine.rawValue, settings.dockerContext].compactMap { $0 }.joined(separator: ":")
    }

    /// Returns once `image` exists on the engine, building it if it does not.
    public func ensure(_ image: RunnerImage, containerfile: String, release: RunnerRelease,
                       on engine: any ContainerEngine, engineKey: String) async throws {
        let key = "\(engineKey) \(image.tag)"
        let task: Task<Void, any Error>
        if let build = running[key] {
            task = build
        } else {
            let folder = contextRoot.appendingPathComponent(
                key.map { $0.isLetter || $0.isNumber || $0 == "." ? $0 : "-" }.reduce(into: "") { $0.append($1) })
            task = Task {
                if try await engine.imageExists(image.tag) { return }
                let context = try RunnerImage.prepareContext(containerfile, in: folder)
                defer { try? FileManager.default.removeItem(at: context) }
                try await engine.buildImage(tag: image.tag, context: context,
                                            arguments: RunnerImage.buildArguments(release))
            }
            running[key] = task
        }
        defer { if running[key] == task { running[key] = nil } }
        try await task.value
    }

    /// The runner now uses `tag`. Returns the tags on this engine that no runner uses any more.
    public func use(_ tag: String, runner: String, engineKey: String) -> [String] {
        let before = Set(used[engineKey, default: [:]].values)
        used[engineKey, default: [:]][runner] = tag
        return before.subtracting(used[engineKey, default: [:]].values).sorted()
    }

    /// The runner is gone. Returns the tags on this engine that no runner uses any more.
    public func forget(runner: String, engineKey: String) -> [String] {
        let before = Set(used[engineKey, default: [:]].values)
        used[engineKey]?[runner] = nil
        return before.subtracting(used[engineKey, default: [:]].values).sorted()
    }
}
