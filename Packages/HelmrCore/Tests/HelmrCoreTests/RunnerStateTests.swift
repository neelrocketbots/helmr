import Foundation
import Testing
@testable import HelmrCore

private let up = ServiceStatus(loaded: true, pid: 100)
private let down = ServiceStatus(loaded: true, pid: nil, lastExitCode: 1)
private func remote(online: Bool, busy: Bool = false) -> RemoteResult {
    .runner(RemoteRunner(id: 9, name: "Mac-widget", isOnline: online, busy: busy))
}
private func resolve(_ service: ServiceStatus = up, _ log: LogSnapshot = .empty, _ remote: RemoteResult,
                     userStopped: Bool = false, offlineFor: TimeInterval? = nil) -> RunnerState {
    StatusResolver.resolve(service: service, log: log, remote: remote,
                           userStopped: userStopped, offlineFor: offlineFor)
}

private func resolve(remote: RemoteResult, userStopped: Bool = false, offlineFor: TimeInterval? = nil) -> RunnerState {
    resolve(up, .empty, remote, userStopped: userStopped, offlineFor: offlineFor)
}

@Test func healthyStates() {
    #expect(resolve(remote: remote(online: true)) == .online)
    #expect(resolve(up, LogSnapshot(currentJob: "build"), remote(online: true, busy: true)) == .busy(job: "build"))
    #expect(resolve(remote: remote(online: true, busy: true)) == .busy(job: nil))
}

@Test func stoppedByTheUserWinsOverEverything() {
    #expect(resolve(.notLoaded, .empty, .missing, userStopped: true) == .stopped)
    // The user stopped it but something loaded it again: report what is really happening.
    #expect(resolve(up, .empty, remote(online: true), userStopped: true) == .online)
}

@Test func registrationLost() {
    #expect(resolve(remote: .missing) == .registrationLost)
    #expect(resolve(down, LogSnapshot(registrationDeleted: true), remote(online: false)) == .registrationLost)
    #expect(resolve(down, LogSnapshot(registrationDeleted: true), .notAsked) == .registrationLost)
}

@Test func offlineNeedsTwoMinutesUnlessTheProcessIsGone() {
    #expect(resolve(up, .empty, remote(online: false), offlineFor: 30) == .connecting)
    #expect(resolve(up, .empty, remote(online: false), offlineFor: 121) == .offline)
    #expect(resolve(down, .empty, remote(online: false), offlineFor: 1) == .offline)
    #expect(resolve(.notLoaded, .empty, remote(online: false)) == .offline)
}

/// launchd keeps the agent loaded after its process exits, and GitHub's "online" lags that exit.
@Test func gitHubsOnlineDoesNotHideAnExitedProcess() {
    #expect(resolve(down, .empty, remote(online: true)) == .offline)
    // Not loaded here (a repair unloaded it, or it runs by hand): GitHub's answer stands.
    #expect(resolve(.notLoaded, .empty, remote(online: true)) == .online)
    #expect(resolve(down, LogSnapshot(registrationDeleted: true), remote(online: true)) == .registrationLost)
    #expect(resolve(ServiceStatus(loaded: true, pid: nil, lastExitCode: 3), .empty, remote(online: true)) == .updating)
}

@Test func updating() {
    #expect(resolve(up, LogSnapshot(updating: true), remote(online: false), offlineFor: 500) == .updating)
    #expect(resolve(ServiceStatus(loaded: true, pid: nil, lastExitCode: 3), .empty, remote(online: false)) == .updating)
}

@Test func gitHubFailureIsUnknownAndNeverLost() {
    let failed = RemoteResult.failed(.transport("offline"))
    #expect(resolve(up, LogSnapshot(registrationDeleted: true), failed)
        == .unknown(GitHubError.transport("offline").explanation))
    #expect(resolve(up, LogSnapshot(currentJob: "build"), failed) == .busy(job: "build"))
    #expect(resolve(remote: .failed(.unauthorized)) == .unknown(GitHubError.unauthorized.explanation))
}

@Test func beforeTheFirstAnswer() {
    #expect(resolve(remote: .notAsked) == .connecting)
    #expect(resolve(.notLoaded, .empty, .notAsked) == .offline)
}

@Test func matchesJobsThisRunnerCanTake() {
    let satisfied: Set<String> = ["self-hosted", "macos", "arm64", "widget"]
    #expect(JobMatcher.matchingCount([["self-hosted", "widget"], ["Self-Hosted", "macOS"], ["ubuntu-latest"],
                                      ["self-hosted", "linux"], []], satisfied: satisfied) == 2)
}
