import Foundation

public enum SupervisorEvent: Equatable, Sendable {
    case reRegistered(lostAt: Date, at: Date)
    case reRegistrationFailed(String)
    case repositoryBecamePublic
    case sessionCreateRemoved
}

public struct Snapshot: Equatable, Sendable {
    public var state: RunnerState
    /// Things that happened during this tick. Each is delivered once.
    public var events: [SupervisorEvent]
    public var queuedMatchingJobs: Int
    public var checkedAt: Date
}

/// Watches one runner and repairs it. All decisions live here; the app only shows them.
public actor Supervisor {
    /// How often GitHub is asked while something is wrong or still settling.
    public static let activeInterval: TimeInterval = 60
    /// How often GitHub is asked while the runner is healthy.
    public static let healthyInterval: TimeInterval = 300
    /// Waits before the second and third re-registration attempts. The first is immediate.
    public static let retryDelays: [TimeInterval] = [60, 300]

    private let config: RunnerConfig
    private let paths: HelmrPaths
    private let github: any GitHubAPI
    private let service: any ServiceControlling
    private let registrar: any Registering
    private let readLog: @Sendable (URL) -> LogSnapshot
    private let now: @Sendable () -> Date

    private var userStopped: Bool
    private var watchQueue: Bool
    private var remote: RemoteResult = .notAsked
    private var lastRemoteCheck: Date?
    private var offlineSince: Date?
    private var lostAt: Date?
    private var attempts = 0
    private var nextAttemptAt: Date?
    private var attention: String?
    private var blockedPublic = false
    private var reloadOwed = false
    private var forceReRegistration = false
    private var queuedMatching = 0
    private var events: [SupervisorEvent] = []
    private var working = false
    private var last: Snapshot?
    private var lastJob: String?

    /// The wait before the next GitHub check, given the state the last tick reported.
    public static func interval(after state: RunnerState?) -> TimeInterval {
        switch state {
        case .online, .busy, .stopped, .blockedPublicRepo: healthyInterval
        default: activeInterval
        }
    }

    public init(config: RunnerConfig, paths: HelmrPaths, github: any GitHubAPI,
                service: any ServiceControlling, registrar: any Registering,
                userStopped: Bool, watchQueue: Bool,
                readLog: @escaping @Sendable (URL) -> LogSnapshot = RunnerLogReader.snapshot(diagDir:),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.config = config
        self.paths = paths
        self.github = github
        self.service = service
        self.registrar = registrar
        self.userStopped = userStopped
        self.watchQueue = watchQueue
        self.readLog = readLog
        self.now = now
    }

    public func setWatchQueue(_ value: Bool) {
        watchQueue = value
        if !value { queuedMatching = 0 }
    }

    public func tick(forceRemote: Bool = false) async -> Snapshot {
        // An actor lets a second call in at every `await`. One tick at a time.
        if working {
            return last ?? Snapshot(state: .connecting, events: [], queuedMatchingJobs: 0, checkedAt: now())
        }
        working = true
        defer { working = false }

        if (try? service.repairSessionCreate(config)) == true {
            events.append(.sessionCreateRemoved)
            reloadOwed = true
        }

        let current = now()
        let log = readLog(paths.diagDir(config))
        // The log knows first when a job starts or ends; GitHub's "busy" would be stale otherwise.
        let jobChanged = log.currentJob != lastJob
        lastJob = log.currentJob
        let interval = Self.interval(after: last?.state)
        let due = lastRemoteCheck.map { current.timeIntervalSince($0) >= interval } ?? true
        if forceRemote || jobChanged || due {
            lastRemoteCheck = current
            await refreshRemote()
        }

        if case .runner(let runner) = remote, !runner.isOnline {
            offlineSince = offlineSince ?? current
        } else {
            offlineSince = nil
        }

        var state: RunnerState
        if blockedPublic {
            state = .blockedPublicRepo
        } else if forceReRegistration {
            forceReRegistration = false
            state = await reRegister(at: current)
        } else if let attention {
            state = .needsAttention(attention)
        } else {
            state = StatusResolver.resolve(
                service: await service.status(config), log: log, remote: remote,
                userStopped: userStopped, offlineFor: offlineSince.map { current.timeIntervalSince($0) })
            if state == .registrationLost, !userStopped {
                if remote == .missing {
                    state = await reRegister(at: current)
                } else {
                    lastRemoteCheck = nil // only the log says so: ask GitHub before touching anything
                }
            }
        }

        if reloadOwed, !state.isBusy, state != .blockedPublicRepo, await service.status(config).loaded {
            try? await service.unload(config)
            try? await service.load(config)
            reloadOwed = false
        }

        let snapshot = Snapshot(state: state, events: events, queuedMatchingJobs: queuedMatching, checkedAt: current)
        events = []
        last = snapshot
        return snapshot
    }

    private func refreshRemote() async {
        do {
            if try await github.repoInfo().isPrivate == false {
                if !blockedPublic {
                    blockedPublic = true
                    events.append(.repositoryBecamePublic)
                }
                try? await service.unload(config)
                return
            }
            blockedPublic = false
            if let runner = try await github.runner(named: config.runnerName) {
                remote = .runner(runner)
            } else {
                remote = .missing
            }
        } catch let error as GitHubError {
            remote = .failed(error)
            return
        } catch {
            remote = .failed(.transport(error.localizedDescription))
            return
        }
        if watchQueue {
            // A token without Actions: read must not hide the runner's own status.
            let labels = (try? await github.queuedJobLabels()) ?? []
            queuedMatching = JobMatcher.matchingCount(labels, satisfied: config.satisfiedLabels)
        }
    }

    private func reRegister(at current: Date) async -> RunnerState {
        if lostAt == nil { lostAt = current }
        if let nextAttemptAt, current < nextAttemptAt { return .registrationLost }
        attempts += 1
        do {
            try await service.unload(config)
            // The server record is gone, so `config.sh remove` has nothing to remove.
            try registrar.clearLocalRegistration(config)
            let token = try await github.registrationToken()
            try await registrar.configure(config, registrationToken: token)
            try service.install(config)
            try await service.load(config)
            events.append(.reRegistered(lostAt: lostAt ?? current, at: now()))
            lostAt = nil
            attempts = 0
            nextAttemptAt = nil
            attention = nil
            remote = .notAsked
            lastRemoteCheck = nil
            return .connecting
        } catch {
            let message = Self.describe(error)
            if attempts > Self.retryDelays.count {
                attention = message
                events.append(.reRegistrationFailed(message))
                return .needsAttention(message)
            }
            nextAttemptAt = current.addingTimeInterval(Self.retryDelays[attempts - 1])
            return .registrationLost
        }
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case let error as GitHubError: error.explanation
        case RegistrarError.configFailed(let output): "config.sh failed: \(output)"
        case ServiceError.launchctl(let detail): "launchd refused the runner service: \(detail)"
        default: error.localizedDescription
        }
    }

    private func resetRetries() {
        attempts = 0
        nextAttemptAt = nil
        attention = nil
    }

    public func start() async throws {
        userStopped = false
        resetRetries()
        lastRemoteCheck = nil
        guard !blockedPublic else { return }
        try service.install(config)
        try await service.load(config)
    }

    public func stop() async throws {
        userStopped = true
        try await service.unload(config)
    }

    /// The menu's "Re-register Now": forgets earlier failures and registers again.
    public func reRegisterNow() async -> Snapshot {
        if !working {
            resetRetries()
            forceReRegistration = true
        }
        return await tick(forceRemote: true)
    }

    /// Unloads the agent, deregisters on GitHub when it can, and clears the local registration.
    /// Returns false when GitHub could not be told; the runner then stays listed there as offline.
    public func remove(deleteFolder: Bool) async throws -> Bool {
        try await service.uninstall(config)
        var deregistered = false
        do {
            if let runner = try await github.runner(named: config.runnerName) {
                try await github.deleteRunner(id: runner.id)
            }
            deregistered = true
        } catch {
            deregistered = false
        }
        try registrar.clearLocalRegistration(config)
        if deleteFolder {
            try? FileManager.default.removeItem(at: paths.runnerRoot(config))
        }
        return deregistered
    }
}
