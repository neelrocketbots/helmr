import Foundation

public struct ServiceStatus: Sendable, Equatable {
    public var loaded: Bool
    public var pid: Int?
    public var lastExitCode: Int?
    public init(loaded: Bool, pid: Int? = nil, lastExitCode: Int? = nil) {
        self.loaded = loaded
        self.pid = pid
        self.lastExitCode = lastExitCode
    }
    public static let notLoaded = ServiceStatus(loaded: false)
}

public enum ServiceError: Error, Equatable {
    case launchctl(String)
    /// The launch agent on disk runs in another folder (the payload), so it is not Helmr's.
    case notHelmrs(String)

    /// The sentence shown to the user when Helmr refused to touch such an agent.
    public static func notHelmrsMessage(_ folder: String) -> String {
        "Helmr left a launch agent alone because it belongs to another folder: \(folder)."
    }
}

public protocol ServiceControlling: Sendable {
    /// Writes the plist and creates the log folder. Does not load anything.
    func install(_ config: RunnerConfig) throws
    /// Whether the plist is on disk. launchd loads every plist there at the next login.
    func isInstalled(_ config: RunnerConfig) -> Bool
    /// Loads the agent and leaves its process running. An agent that is loaded but whose process
    /// exited is started again: without `KeepAlive`, launchd keeps such a job until asked.
    func load(_ config: RunnerConfig) async throws
    func unload(_ config: RunnerConfig) async throws
    func status(_ config: RunnerConfig) async -> ServiceStatus
    /// Removes `SessionCreate` from the plist on disk, and points it at the program `install`
    /// would write (`PlistRepairs.program`). Returns what it changed; the agent then needs a
    /// reload. Throws `ServiceError.notHelmrs`, touching nothing, when the plist runs in another
    /// folder.
    func repairPlist(_ config: RunnerConfig) throws -> PlistRepairs
    /// Unloads the agent and deletes its plist.
    func uninstall(_ config: RunnerConfig) async throws
}

/// What `ServiceControlling.repairPlist` changed in a runner's plist.
public struct PlistRepairs: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    /// `SessionCreate` was removed.
    public static let sessionCreate = PlistRepairs(rawValue: 1 << 0)
    /// The agent now starts the program `install` writes: Helmr's launcher, or runsvc.sh when
    /// the launcher it named is gone.
    public static let program = PlistRepairs(rawValue: 1 << 1)
}

/// Finds Helmr's signed launcher, `Contents/MacOS/helmr-launcher` (Launcher/main.c).
public enum RunnerLauncher {
    /// The launcher in `bundle`, only when the app is in /Applications or ~/Applications: launch
    /// agents outlive the app, so they must not name a copy that is translocated, on a disk image,
    /// or a development build that may be deleted. nil there, or when the launcher is missing.
    public static func locate(bundle: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let folder = bundle.standardizedFileURL.deletingLastPathComponent().path
        let allowed = ["/Applications", home.appendingPathComponent("Applications").standardizedFileURL.path]
        guard allowed.contains(folder) else { return nil }
        let launcher = bundle.appendingPathComponent("Contents/MacOS/helmr-launcher")
        return FileManager.default.isExecutableFile(atPath: launcher.path) ? launcher : nil
    }
}

public struct LaunchAgentService: ServiceControlling {
    private static let launchctl = URL(fileURLWithPath: "/bin/launchctl")
    private let paths: HelmrPaths
    private let commands: any CommandRunning
    private let uid: uid_t
    /// Helmr's signed launcher (`RunnerLauncher`); nil starts runsvc.sh directly.
    private let launcher: URL?

    public init(paths: HelmrPaths, commands: any CommandRunning, uid: uid_t = getuid(), launcher: URL? = nil) {
        self.paths = paths
        self.commands = commands
        self.uid = uid
        self.launcher = launcher
    }

    private func target(_ config: RunnerConfig) -> String { "gui/\(uid)/\(config.serviceLabel)" }

    private func launchctl(_ arguments: [String]) async throws -> CommandResult {
        try await commands.run(Self.launchctl, arguments, environment: [:], cwd: nil, timeout: 30)
    }

    public func install(_ config: RunnerConfig) throws {
        let plistURL = paths.plistURL(config)
        try FileManager.default.createDirectory(
            at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.logDir(config), withIntermediateDirectories: true)
        try LaunchAgentPlist.data(config: config, paths: paths, launcher: launcher).write(to: plistURL, options: .atomic)
    }

    public func isInstalled(_ config: RunnerConfig) -> Bool {
        FileManager.default.fileExists(atPath: paths.plistURL(config).path)
    }

    public func load(_ config: RunnerConfig) async throws {
        let current = await status(config)
        if current.loaded {
            if current.pid == nil { try await kickstart(config) }
            return
        }
        let result = try await launchctl(["bootstrap", "gui/\(uid)", paths.plistURL(config).path])
        if result.exitCode != 0, await !status(config).loaded {
            throw ServiceError.launchctl(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// Starts the process of a loaded agent. Does nothing to a process that is running.
    private func kickstart(_ config: RunnerConfig) async throws {
        let result = try await launchctl(["kickstart", target(config)])
        if result.exitCode != 0 {
            throw ServiceError.launchctl(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    public func unload(_ config: RunnerConfig) async throws {
        guard await status(config).loaded else { return }
        _ = try await launchctl(["bootout", target(config)])
        for _ in 0..<40 {
            if await !status(config).loaded { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw ServiceError.launchctl("The runner service did not stop within 10 seconds.")
    }

    public func status(_ config: RunnerConfig) async -> ServiceStatus {
        guard let result = try? await launchctl(["print", target(config)]), result.exitCode == 0 else {
            return .notLoaded
        }
        return Self.parsePrint(result.stdout)
    }

    /// Without a launcher (a development build, or an app outside Applications), a plist naming
    /// another launcher is left alone while that launcher exists: it is most likely the installed
    /// Helmr's, which would only point it back.
    public func repairPlist(_ config: RunnerConfig) throws -> PlistRepairs {
        let plistURL = paths.plistURL(config)
        // The same check as `uninstall`: never rewrite a launch agent that is not Helmr's.
        if let folder = LaunchAgentPlist.foreignFolder(at: plistURL, runnerRoot: paths.runnerRoot(config)) {
            throw ServiceError.notHelmrs(folder)
        }
        guard var data = try? Data(contentsOf: plistURL) else { return [] }
        var repairs: PlistRepairs = []
        if LaunchAgentPlist.hasSessionCreate(data) {
            data = try LaunchAgentPlist.removingSessionCreate(data)
            repairs.insert(.sessionCreate)
        }
        let wanted = LaunchAgentPlist.programArguments(config: config, paths: paths, launcher: launcher)
        let current = LaunchAgentPlist.programArguments(of: data)
        if current != wanted,
           launcher != nil || !FileManager.default.isExecutableFile(atPath: current?.first ?? "") {
            data = try LaunchAgentPlist.settingProgram(data, to: wanted)
            repairs.insert(.program)
        }
        if !repairs.isEmpty { try data.write(to: plistURL, options: .atomic) }
        return repairs
    }

    /// Refuses, touching nothing, only when the plist on disk names another folder. A damaged
    /// plist is most likely Helmr's own, so it is removed: refusing it would leave Helmr unable to
    /// stop its runner. A plist that vanished meanwhile is fine: another uninstall got there first.
    public func uninstall(_ config: RunnerConfig) async throws {
        let plistURL = paths.plistURL(config)
        // Never unload or delete a launch agent that points somewhere else: it is not Helmr's.
        if let folder = LaunchAgentPlist.foreignFolder(at: plistURL, runnerRoot: paths.runnerRoot(config)) {
            throw ServiceError.notHelmrs(folder)
        }
        try await unload(config)
        do {
            try FileManager.default.removeItem(at: plistURL)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Already gone: another uninstall got there first.
        }
    }

    /// Reads `pid = N` and `last exit code = N` from `launchctl print` output.
    public static func parsePrint(_ text: String) -> ServiceStatus {
        var status = ServiceStatus(loaded: true)
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if status.pid == nil, line.hasPrefix("pid = ") {
                status.pid = Int(line.dropFirst("pid = ".count))
            } else if status.lastExitCode == nil, line.hasPrefix("last exit code = ") {
                status.lastExitCode = Int(line.dropFirst("last exit code = ".count))
            }
        }
        return status
    }
}
