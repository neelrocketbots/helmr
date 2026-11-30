import Foundation

public struct CommandResult: Sendable, Equatable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum CommandError: Error, Equatable {
    case timedOut
}

public protocol CommandRunning: Sendable {
    /// `environment` is added on top of this process's environment.
    func run(_ executable: URL, _ arguments: [String], environment: [String: String],
             cwd: URL?, timeout: TimeInterval) async throws -> CommandResult
}

/// Runs a child process. Output goes to files, not pipes, so a chatty child cannot block.
public struct ProcessCommandRunner: CommandRunning {
    public init() {}

    private final class TimeoutFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        func fire() { lock.withLock { fired = true } }
        var didFire: Bool { lock.withLock { fired } }
    }

    public func run(_ executable: URL, _ arguments: [String], environment: [String: String],
                    cwd: URL?, timeout: TimeInterval) async throws -> CommandResult {
        let scratch = FileManager.default.temporaryDirectory
        let outURL = scratch.appendingPathComponent("helmr-\(UUID().uuidString).out")
        let errURL = scratch.appendingPathComponent("helmr-\(UUID().uuidString).err")
        FileManager.default.createFile(atPath: outURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        FileManager.default.createFile(atPath: errURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        defer {
            try? FileManager.default.removeItem(at: outURL)
            try? FileManager.default.removeItem(at: errURL)
        }
        let outHandle = try FileHandle(forWritingTo: outURL)
        let errHandle = try FileHandle(forWritingTo: errURL)
        defer {
            try? outHandle.close()
            try? errHandle.close()
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = cwd
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outHandle
        process.standardError = errHandle

        let flag = TimeoutFlag()
        let killer = DispatchWorkItem {
            if process.isRunning {
                flag.fire()
                process.terminate()
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        defer { killer.cancel() }

        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { finished in
                continuation.resume(returning: finished.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        if flag.didFire { throw CommandError.timedOut }

        let stdout = String(decoding: (try? Data(contentsOf: outURL)) ?? Data(), as: UTF8.self)
        let stderr = String(decoding: (try? Data(contentsOf: errURL)) ?? Data(), as: UTF8.self)
        return CommandResult(exitCode: status, stdout: stdout, stderr: stderr)
    }
}
