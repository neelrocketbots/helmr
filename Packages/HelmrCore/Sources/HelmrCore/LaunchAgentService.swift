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
    /// Removes `SessionCreate` from the plist on disk. Returns true when it was there.
    func repairSessionCreate(_ config: RunnerConfig) throws -> Bool
    /// Unloads the agent and deletes its plist.
    func uninstall(_ config: RunnerConfig) async throws
}

public struct LaunchAgentService: ServiceControlling {
    private static let launchctl = URL(fileURLWithPath: "/bin/launchctl")
    private let paths: HelmrPaths
    private let commands: any CommandRunning
    private let uid: uid_t

    public init(paths: HelmrPaths, commands: any CommandRunning, uid: uid_t = getuid()) {
        self.paths = paths
        self.commands = commands
        self.uid = uid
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
        try LaunchAgentPlist.data(config: config, paths: paths).write(to: plistURL, options: .atomic)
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

    public func repairSessionCreate(_ config: RunnerConfig) throws -> Bool {
        let plistURL = paths.plistURL(config)
        guard let data = try? Data(contentsOf: plistURL), LaunchAgentPlist.hasSessionCreate(data) else {
            return false
        }
        try LaunchAgentPlist.removingSessionCreate(data).write(to: plistURL, options: .atomic)
        return true
    }

    /// Refuses, touching nothing, when the plist on disk is not Helmr's. A plist that vanished
    /// meanwhile is fine: another uninstall got there first.
    public func uninstall(_ config: RunnerConfig) async throws {
        let plistURL = paths.plistURL(config)
        // Never unload or delete a launch agent that points somewhere else: it is not Helmr's.
        if let folder = try agentFolder(config), folder != paths.runnerRoot(config).path {
            throw ServiceError.launchctl(
                "A launch agent named \(config.serviceLabel) exists but runs in \(folder), so Helmr left it alone.")
        }
        try await unload(config)
        do {
            try FileManager.default.removeItem(at: plistURL)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Already gone: another uninstall got there first.
        }
    }

    /// The `WorkingDirectory` of the plist on disk, or nil when there is no plist. Throws when a
    /// plist is there but Helmr cannot tell which folder it runs in: it may not be Helmr's.
    private func agentFolder(_ config: RunnerConfig) throws -> String? {
        let plistURL = paths.plistURL(config)
        let data: Data
        do {
            data = try Data(contentsOf: plistURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            throw ServiceError.launchctl(
                "Helmr could not read the launch agent \(plistURL.path), so it left it alone: \(error.localizedDescription)")
        }
        guard let folder = LaunchAgentPlist.workingDirectory(of: data) else {
            throw ServiceError.launchctl(
                "A launch agent named \(config.serviceLabel) exists but names no folder Helmr made, so Helmr left it alone.")
        }
        return folder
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
