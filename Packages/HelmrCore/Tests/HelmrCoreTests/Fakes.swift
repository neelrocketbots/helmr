import Foundation
@testable import HelmrCore

/// Records every command instead of running it.
final class FakeCommands: CommandRunning, @unchecked Sendable {
    struct Call: Equatable {
        var executable: String
        var arguments: [String]
        var environment: [String: String]
        var cwd: String?
    }
    var calls: [Call] = []
    var result = CommandResult(exitCode: 0)

    func run(_ executable: URL, _ arguments: [String], environment: [String: String],
             cwd: URL?, timeout: TimeInterval) async throws -> CommandResult {
        calls.append(Call(executable: executable.path, arguments: arguments,
                          environment: environment, cwd: cwd?.path))
        return result
    }
}
