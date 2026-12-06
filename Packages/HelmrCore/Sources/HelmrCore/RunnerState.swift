import Foundation

public enum RunnerState: Equatable, Sendable {
    case online
    case busy(job: String?)
    /// The process is up and GitHub has not counted it online yet.
    case connecting
    case offline
    case registrationLost
    case updating
    case stopped
    case needsAttention(String)
    case unknown(String)
    case blockedPublicRepo
    /// An isolated runner between jobs: starting its engine, building its image or starting a
    /// fresh container. Holds what it is doing, as a sentence.
    case preparing(String)

    public var isBusy: Bool {
        if case .busy = self { return true }
        return false
    }
}

/// GitHub's latest answer about the runner.
public enum RemoteResult: Equatable, Sendable {
    case notAsked
    case runner(RemoteRunner)
    case missing
    case failed(GitHubError)
}

public enum StatusResolver {
    /// How long GitHub may report offline before the menu says so. Covers restarts and updates.
    public static let offlineGrace: TimeInterval = 120

    public static func resolve(service: ServiceStatus, log: LogSnapshot, remote: RemoteResult,
                               userStopped: Bool, offlineFor: TimeInterval?) -> RunnerState {
        if userStopped, !service.loaded { return .stopped }
        switch remote {
        case .missing:
            return .registrationLost
        case .runner(let runner):
            if runner.busy { return .busy(job: log.currentJob) }
            // launchd keeps the agent loaded after its process exits, and GitHub's "online" can
            // lag that exit: the exited process is the truth.
            let processExited = service.loaded && service.pid == nil
            if runner.isOnline, !processExited { return .online }
            if log.registrationDeleted { return .registrationLost }
            if log.updating || service.lastExitCode == 3 { return .updating }
            if service.pid == nil { return .offline }
            return (offlineFor ?? 0) > offlineGrace ? .offline : .connecting
        case .failed(let error):
            if service.pid != nil, let job = log.currentJob { return .busy(job: job) }
            return .unknown(error.explanation)
        case .notAsked:
            if log.registrationDeleted { return .registrationLost }
            return service.pid == nil ? .offline : .connecting
        }
    }
}

public enum JobMatcher {
    /// How many queued jobs ask only for labels this runner has.
    public static func matchingCount(_ jobLabels: [[String]], satisfied: Set<String>) -> Int {
        jobLabels.count { labels in
            !labels.isEmpty && labels.allSatisfy { satisfied.contains($0.lowercased()) }
        }
    }
}
